#!/usr/bin/env bash
# Regenerate tools_ps4/mesa-neo.patch from the live Mesa winsys.
#
# build-mesa.sh produces the live ac_ps4_drm.c as:
#   canonical $DOLPHINPS4/port/mesa/ac_ps4_drm.c
#   -> strip CR, /data/DolphinPS4/ -> /data/GoldenEye64/
#   -> errno fix on the two wait helpers
#   -> patch mesa-neo.patch
# so the patch's pre-image is everything up to "-> patch". This rebuilds that
# pre-image and diffs it against the live file, then verifies the result by
# applying it to a fresh pre-image and comparing byte for byte.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
[ -f "$HERE/env.sh" ] || HERE=/mnt/c/OpenCode/PS4/GoldenEye/goldeneye-ps4/tools_ps4
# shellcheck disable=SC1091
source "$HERE/env.sh"
ge_dolphinps4
MESA="$HOME/dolphinps4-build/src/mesa"
CANON="$DOLPHINPS4/port/mesa/ac_ps4_drm.c"
LIVE="$MESA/src/amd/common/ac_ps4_drm.c"
OUT="$(cd "$HERE/.." && pwd)/tools_ps4/mesa-neo.patch"
TMP="$(mktemp -d)"

tr -d '\015' < "$CANON" | sed -e 's#/data/DolphinPS4/#/data/GoldenEye64/#g' > "$TMP/pre.c"
perl -0pi -e '
  s/   return ps4_wait_common\(\(ac_drm_device \*\)p, handles, NULL, count, timeout_nsec, flags, first\);\n/   const int r = ps4_wait_common((ac_drm_device *)p, handles, NULL, count, timeout_nsec, flags, first);\n   if (r < 0)\n      errno = -r;\n   return r;\n/;
  s/   return ps4_wait_common\(\(ac_drm_device \*\)p, handles, points, count, timeout_nsec, flags, first\);\n/   const int r = ps4_wait_common((ac_drm_device *)p, handles, points, count, timeout_nsec, flags, first);\n   if (r < 0)\n      errno = -r;\n   return r;\n/;
' "$TMP/pre.c"
[ "$(grep -c 'errno = -r;' "$TMP/pre.c")" -ge 2 ] || { echo "pre-image: errno fix missing" >&2; exit 1; }

cp "$TMP/pre.c" "$TMP/check.c"
diff -u --label a/ac_ps4_drm.c --label b/ac_ps4_drm.c "$TMP/pre.c" "$LIVE" > "$TMP/new.patch" || true

# Verify: apply to a fresh pre-image, the result must equal the live file.
patch --quiet "$TMP/check.c" < "$TMP/new.patch"
cmp -s "$TMP/check.c" "$LIVE" || { echo "verify failed: patched != live" >&2; exit 1; }

cp "$TMP/new.patch" "$OUT"
cp "$TMP/new.patch" "$HOME/n64ge/pcport/tools_ps4/mesa-neo.patch"
echo "regenerated $OUT ($(grep -c '^@@' "$OUT") hunks, $(wc -l < "$OUT") lines), verified"
rm -rf "$TMP"
