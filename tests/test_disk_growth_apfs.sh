#!/bin/bash
# Grows a real APFS disk with a partition after the main container, the way a Henge Mac's disk is laid out, then has
# macOS check both file systems, grow the container into the new space, and compare every file.
set -euxo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d)
IMG="$T/disk.img"
DEV=""
attach() { DEV=$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nobrowse "$IMG" | awk 'NR==1{print $1}')
  for _ in $(seq 30); do [ -e /Volumes/GrowMain/a ] && [ -e /Volumes/GrowTail/b ] && return 0; sleep 1; done; return 1; }
# Unmounted and ejected properly, as a Mac that shuts down: pulled out by force just after a resize, a disk can come
# back with the size it had before it.
detach() {
  sync
  for _ in $(seq 30); do
    if diskutil unmountDisk "$DEV" && diskutil eject "$DEV"; then DEV=""; return 0; fi
    sleep 2
  done
  return 1
}
trap '[ -n "$DEV" ] && hdiutil detach "$DEV" -force; rm -rf "$T"' EXIT

mkfile -n 3g "$IMG"
DEV=$(hdiutil attach -imagekey diskimage-class=CRawDiskImage -nomount "$IMG" | awk 'NR==1{print $1}')
diskutil partitionDisk "$DEV" 2 GPT APFS GrowMain 2g APFS GrowTail 0b
dd if=/dev/urandom of=/Volumes/GrowMain/a bs=1m count=300
dd if=/dev/urandom of=/Volumes/GrowTail/b bs=1m count=200
SUM_A=$(shasum -a 256 < /Volumes/GrowMain/a); SUM_B=$(shasum -a 256 < /Volumes/GrowTail/b)
diskutil list "$DEV"
MAIN=$(diskutil info -plist /Volumes/GrowMain | plutil -extract APFSPhysicalStores.0.APFSPhysicalStore raw -)
PART=${MAIN##*s}
detach

build/test_disk_growth "$IMG" 8
attach
diskutil list "$DEV"
diskutil verifyDisk "$DEV"
diskutil verifyVolume /Volumes/GrowMain
diskutil verifyVolume /Volumes/GrowTail
[ "$(shasum -a 256 < /Volumes/GrowMain/a)" = "$SUM_A" ]
[ "$(shasum -a 256 < /Volumes/GrowTail/b)" = "$SUM_B" ]
diskutil apfs resizeContainer "${DEV}s$PART" 0
# Look again from a fresh attach, as after restarting the Mac: the size df gives right after a live resize is stale.
detach
attach
diskutil list "$DEV"
# diskutil can go on giving the old size for a while, and a resize can be lost with the eject (both seen on GitHub's Macs):
# then it is asked for again, as a person would.
for try in $(seq 24); do
  SIZE=$(diskutil info -plist /Volumes/GrowMain | plutil -extract APFSContainerSize raw -)
  [ "$SIZE" -ge 7000000000 ] && break
  [ "$try" = 12 ] && diskutil apfs resizeContainer "${DEV}s$PART" 0
  sleep 2
done
[ "$SIZE" -ge 7000000000 ]
[ "$(df -g /Volumes/GrowMain | awk 'NR==2{print $2}')" -ge 6 ]
[ "$(shasum -a 256 < /Volumes/GrowMain/a)" = "$SUM_A" ]
diskutil verifyVolume /Volumes/GrowMain
detach
# The free space Henge shows, read from the image alone, is what macOS says it is (to 1%: unmounting writes a little).
check_free() {
  attach
  WANT=$(diskutil info -plist /Volumes/GrowMain | plutil -extract APFSContainerFree raw -)
  detach
  GOT=$(build/test_disk_growth "$IMG")
  DIFF=$((GOT > WANT ? GOT - WANT : WANT - GOT))
  echo "free: macOS $WANT, Henge $GOT"
  [ "$WANT" -gt 0 ] && [ $((DIFF * 100)) -le "$WANT" ]
}
check_free
attach
dd if=/dev/urandom of=/Volumes/GrowMain/c bs=1m count=1500
detach
BEFORE=$GOT
check_free
[ $((BEFORE - GOT)) -ge 1500000000 ] # and it goes down as the Mac fills up
# Compacting: a disk with many files and half of them deleted. First everything taken to
# be free is written over, which macOS must not notice; then it is given back, and the image gets smaller.
attach
mkdir /Volumes/GrowMain/many
for i in $(seq 600); do head -c $((RANDOM * 16 + 1)) /dev/urandom > /Volumes/GrowMain/many/$i; done
dd if=/dev/urandom of=/Volumes/GrowMain/kept bs=1m count=100
sync
detach
attach
for i in $(seq 1 2 599); do rm /Volumes/GrowMain/many/$i; done
rm /Volumes/GrowMain/c
sums() { (cd /Volumes/GrowMain && find a kept many -type f | sort | xargs shasum -a 256 | shasum -a 256); }
ALL=$(sums)
detach
build/test_disk_growth scribble "$IMG"
FULL=$(du -k "$IMG" | cut -f1)
attach
diskutil verifyVolume /Volumes/GrowMain
[ "$(sums)" = "$ALL" ]
detach
build/test_disk_growth compact "$IMG"
SMALL=$(du -k "$IMG" | cut -f1)
echo "image: $FULL KB, compacted $SMALL KB"
[ "$SMALL" -lt 1200000 ] && [ $((FULL - SMALL)) -ge 3000000 ]
attach
diskutil verifyDisk "$DEV"
diskutil verifyVolume /Volumes/GrowMain
diskutil verifyVolume /Volumes/GrowTail
[ "$(sums)" = "$ALL" ]
[ "$(shasum -a 256 < /Volumes/GrowTail/b)" = "$SUM_B" ]
dd if=/dev/urandom of=/Volumes/GrowMain/again bs=1m count=500 # and it can be used again
diskutil verifyVolume /Volumes/GrowMain
[ "$(sums)" = "$ALL" ]
detach
echo "disk growth on APFS ok"
