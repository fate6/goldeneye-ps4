#!/usr/bin/env bash
# Build the GoldenEye 64 variant of DolphinPS4's RADV-on-GNM Mesa into
# ~/dolphinps4-build/build/mesa-ge64 (from the x360 port's build-mesa-ge.sh):
#  - the PS4 winsys (port/mesa/ac_ps4_drm.c) logs to /data/GoldenEye64;
#  - fence waits set errno like the DRM ioctl (else every "not done yet" poll
#    became VK_ERROR_UNKNOWN);
#  - geometry-shader rings >= 16 MiB (the system owns the ring size registers;
#    unused by this renderer, kept so the build matches the tested Mesa);
#  - PS4 Pro Neo mode detection: clock and log, and the raster config
#    experiment GE_RASTER=0/1/2 (tools_ps4/mesa-neo.patch, ac_gpu_info.c).
# The Mesa source tree is shared with DolphinPS4's build; each run puts the
# right ac_ps4_drm.c in place, so run DolphinPS4's build-mesa.sh again before
# DolphinPS4 work.
#   tools_ps4/build-mesa.sh [setup]
set -euo pipefail
source "$(dirname "$0")/env.sh"
ge_dolphinps4
ROOT="${PS4_BUILD_ROOT:-$HOME/dolphinps4-build}"
MESA="$ROOT/src/mesa"
SRC="$DOLPHINPS4/port/mesa/ac_ps4_drm.c"
OUT="$ROOT/build/mesa-ge64"

script="$(mktemp)"
sed -e "s#build=\"\$ROOT/build/mesa\"#build=\"$OUT\"#" \
    -e 's#^tr -d .*port/mesa/ac_ps4_drm\.c.*$#true  \# ac_ps4_drm.c put in place by tools_ps4/build-mesa.sh#' \
    "$DOLPHINPS4/scripts/build-mesa.sh" > "$script"
grep -q "$OUT" "$script" || { echo "build-mesa.sh layout changed: build dir not patched" >&2; exit 1; }
grep -q "put in place by tools_ps4/build-mesa.sh" "$script" \
  || { echo "build-mesa.sh layout changed: ac_ps4_drm.c copy not replaced" >&2; exit 1; }

tr -d '\015' < "$SRC" | sed -e 's#/data/DolphinPS4/#/data/GoldenEye64/#g' \
  > "$MESA/src/amd/common/ac_ps4_drm.c"

perl -0pi -e '
  s/   return ps4_wait_common\(\(ac_drm_device \*\)p, handles, NULL, count, timeout_nsec, flags, first\);\n/   const int r = ps4_wait_common((ac_drm_device *)p, handles, NULL, count, timeout_nsec, flags, first);\n   if (r < 0)\n      errno = -r;\n   return r;\n/;
  s/   return ps4_wait_common\(\(ac_drm_device \*\)p, handles, points, count, timeout_nsec, flags, first\);\n/   const int r = ps4_wait_common((ac_drm_device *)p, handles, points, count, timeout_nsec, flags, first);\n   if (r < 0)\n      errno = -r;\n   return r;\n/;
' "$MESA/src/amd/common/ac_ps4_drm.c"
[ "$(grep -c 'errno = -r;' "$MESA/src/amd/common/ac_ps4_drm.c")" -ge 2 ] \
  || { echo "ac_ps4_drm.c changed: wait errno fix not patched" >&2; exit 1; }

# PS4 Pro Neo mode: detected at run time (sceKernelIsNeoMode); the base tiling stays.
patch --quiet --forward "$MESA/src/amd/common/ac_ps4_drm.c" < "$(dirname "$0")/mesa-neo.patch" \
  || { echo "ac_ps4_drm.c changed: mesa-neo.patch does not apply" >&2; exit 1; }

INFO="$MESA/src/amd/vulkan/radv_shader_info.c"
if ! grep -q "GE PS4 GS ring minimum" "$INFO"; then
  perl -0pi -e '
    s/(   out->gsvs_ring_size = MIN2\(gsvs_ring_size, max_size\);\n)/$1   \/\* GE PS4 GS ring minimum: the hardware ring size is the system one, not ours. \*\/\n   out->esgs_ring_size = MAX2(out->esgs_ring_size, 16u << 20);\n   out->gsvs_ring_size = MAX2(out->gsvs_ring_size, 16u << 20);\n/;
  ' "$INFO"
fi
[ "$(grep -c 'GE PS4 GS ring minimum' "$INFO")" -eq 1 ] \
  || { echo "radv_shader_info.c changed: GS ring minimum not patched" >&2; exit 1; }

# Raster config experiment (GE_RASTER, mesa-neo.patch): the winsys picks it;
# the weak default keeps DolphinPS4's build (same Mesa tree) on Bonaire's.
GPU="$MESA/src/amd/common/ac_gpu_info.c"
if ! grep -q "GE PS4 raster" "$GPU"; then
  perl -0pi -e '
    s/(void ac_get_raster_config\(const struct radeon_info \*info)/\/\* GE PS4 raster: 0 = Mesa default; the GoldenEye 64 winsys (ac_ps4_drm.c) overrides this. \*\/\nint ac_ps4_raster_mode(void);\n__attribute__((weak)) int ac_ps4_raster_mode(void)\n{\n   return 0;\n}\n\n$1/;
    s/(   \/\* drm\/radeon on Kaveri is buggy)/   if (info->family == CHIP_BONAIRE && ac_ps4_raster_mode() >= 2) { \/\* GE PS4 raster: Neo, 4 SEs \/ 16 RBs (as Hawaii) \*\/\n      raster_config = 0x3a00161a;\n      raster_config_1 = 0x0000002e;\n   } else if (info->family == CHIP_BONAIRE && ac_ps4_raster_mode() == 1) { \/\* GE PS4 raster: 2 SEs \/ 8 RBs (as Tahiti) \*\/\n      raster_config = 0x2a00126a;\n      raster_config_1 = 0x00000000;\n   }\n\n$1/;
  ' "$GPU"
fi
[ "$(grep -c 'GE PS4 raster' "$GPU")" -eq 3 ] \
  || { echo "ac_gpu_info.c changed: raster config experiment not patched" >&2; exit 1; }
# Modes 4 and 5 keep the system's raster config (CLEAR_STATE) instead of writing one.
CMDBUF="$MESA/src/amd/common/ac_cmdbuf.c"
if ! grep -q "GE PS4 raster" "$CMDBUF"; then
  perl -0pi -e '
    s/(static void\nac_set_raster_config\(const struct radeon_info \*info, struct ac_pm4_state \*pm4\)\n\{\n)/int ac_ps4_raster_mode(void);\n\n$1   if (ac_ps4_raster_mode() >= 4) \/\* GE PS4 raster: keep the system value from CLEAR_STATE \*\/\n      return;\n\n/;
  ' "$CMDBUF"
fi
[ "$(grep -c 'GE PS4 raster' "$CMDBUF")" -eq 1 ] \
  || { echo "ac_cmdbuf.c changed: raster config skip not patched" >&2; exit 1; }
# Modes 6/8/9/11: tiled colour targets and textures use the Neo alternate tile
# table (mode 10 leaves ALT off deliberately).
DESC="$MESA/src/amd/common/ac_descriptors.c"
if ! grep -q "GE PS4 raster" "$DESC"; then
  perl -0pi -e '
    s/(\nvoid\nac_build_texture_descriptor\()/\nint ac_ps4_raster_mode(void);\nint ac_ps4_alt_1d(void);\n$1/;
    s/(      desc\[3\] \|= S_008F1C_TILING_INDEX\(index\);\n)/$1      if (ac_ps4_raster_mode() >= 6 \&\& ac_ps4_raster_mode() != 10 \&\& (base_level_info->mode == RADEON_SURF_MODE_2D || ac_ps4_alt_1d()))\n         desc[6] |= 1u << 24; \/\* GE PS4 raster: Neo ALT_TILE_MODE \*\/\n/;
    s/(      cb->cb_color_attrib \|= S_028C74_TILE_MODE_INDEX\(tile_mode_index\);\n)/$1      if (ac_ps4_raster_mode() >= 6 \&\& ac_ps4_raster_mode() != 10 \&\& (level_info->mode == RADEON_SURF_MODE_2D || ac_ps4_alt_1d()))\n         cb->cb_color_info |= 1u << 31; \/\* GE PS4 raster: Neo ALT_TILE_MODE \*\/\n/;
  ' "$DESC"
fi
[ "$(grep -c 'GE PS4 raster' "$DESC")" -eq 2 ] \
  || { echo "ac_descriptors.c changed: ALT_TILE_MODE not patched" >&2; exit 1; }
# GE PS4 Neo model fix (2026-12-20): Sony's GNM GpuAddress table uses kPipeConfigP16
# (0x12) for 16-pipe surfaces, one past AMD's last encoding. Addrlib stores the field as
# enum + 1, so raw 0x12 becomes ADDR_PIPECFG_UNUSED and its bank/tile equations take the
# default branch (the GoldenEye mode-9 text corruption). Model it as AMD's
# P16_32x32_16x16 (0x11) in a private copy for addrlib only; the hardware-facing table
# stays at 0x12 (depth descriptors read info->si_tile_mode_array directly).
SURF="$MESA/src/amd/common/ac_surface.c"
if ! grep -q "GE PS4 kPipeConfigP16 model" "$SURF"; then
  perl -0pi -e '
    s/(   ADDR_CREATE_INPUT addrCreateInput = \{0\};\n)/   \/* GE PS4 kPipeConfigP16 model: addrlib copy below, hardware table unchanged. *\/\n   uint32_t ge_tile_config[ARRAY_SIZE(info->si_tile_mode_array)];\n$1/;
    s/(      regValue\.pTileConfig = )info->si_tile_mode_array;/\n      for (unsigned i = 0; i < ARRAY_SIZE(ge_tile_config); i++) {\n         uint32_t v = info->si_tile_mode_array[i];\n         if (((v >> 6) \& 0x1f) == 0x12)\n            v = (v \& ~(0x1fu << 6)) | (0x11u << 6);\n         ge_tile_config[i] = v;\n      }\n      $1ge_tile_config;/;
  ' "$SURF"
fi
[ "$(grep -c 'ge_tile_config' "$SURF")" -ge 4 ] \
  || { echo "ac_surface.c changed: Neo kPipeConfigP16 model not patched" >&2; exit 1; }

HERE_DIR="$DOLPHINPS4/scripts"
cp "$script" "$HERE_DIR/.build-mesa-ge64.tmp.sh"
chmod +x "$HERE_DIR/.build-mesa-ge64.tmp.sh"
"$HERE_DIR/.build-mesa-ge64.tmp.sh" "${1:-}"
rm -f "$HERE_DIR/.build-mesa-ge64.tmp.sh" "$script"
echo "mesa-ge64 built in $OUT"
