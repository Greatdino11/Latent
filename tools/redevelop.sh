#!/bin/zsh
# Re-develop frames on the phone from this Mac (phone unlocked, same Wi-Fi or plugged in):
#   tools/redevelop.sh <stock id, or - for each frame's own> <frame> [frame ...]
# Frames are the 13-digit names in Documents/Roll. Negatives and settings are kept; Photos copies update the next
# time Latent is opened normally.
set -e
[ $# -ge 2 ] || { sed -n '2,5p' "$0"; exit 2; }
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
D=${LATENT_DEVICE:-$(sed -n 's/^DEVICE=//p' "${0:A:h}/../install-when-ready.sh")}; A=dev.latentcam.app11da0f; RUN=$(date +%s)
[ "$1" = - ] && STOCK=() || STOCK=("-stock=$1"); shift
OUT=$(mktemp); trap 'rm -f "$OUT"' EXIT
xcrun devicectl device process launch --terminate-existing --device $D $A "-redevelop=${(j:,:)@}" "-run=$RUN" $STOCK | grep -iE "launched|error"
for i in {1..$((20 + $# * 6))}; do
  sleep 3
  xcrun devicectl device copy from --device $D --domain-type appDataContainer --domain-identifier $A \
    --source Documents/Debug/redevelop.txt --destination "$OUT" >/dev/null 2>&1 || continue
  grep -q "^run $RUN " "$OUT" && grep -q "^finished" "$OUT" && { cat "$OUT"; exit 0; }
done
echo "did not finish; last progress:"; cat "$OUT"; exit 1
