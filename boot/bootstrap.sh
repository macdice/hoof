#!/bin/sh
# boot/bootstrap.sh: build hoof with no Pony compiler, from POSIX awk and
# a C compiler (HOOF_BOOT=awk ./build.sh runs it).
#
#   hoof0  hoof's sources translated to C by boot/pony2c.awk, compiled
#          with boot/rt.c (slow, untyped, but a compiler)
#   hoof1  hoof compiled by hoof0, -O0 (hoof0's optimiser isn't trusted)
#   build/hoof  hoof compiled by hoof1: the same, byte for byte, as hoof
#          built by any other route
#
# AWK and CC choose the tools.  hoof0 needs a collector to compile hoof
# in a few GB: the Boehm collector's library (libgc), if one links;
# without it nothing is freed and it needs far more memory.
set -e
cd "$(dirname "$0")/.."
AWK=${AWK:-awk}
CC=${CC:-cc}
tools/fetch-packages
mkdir -p build/boot
files="$(find src -name '*.pony' | sort) $(ls packages/collections/*.pony | grep -v _test)
  boot/lib/files/files.pony boot/lib/time/time.pony"
echo "hoof0: pony2c"
LC_ALL=C $AWK -f boot/pony2c.awk boot/rt.c $files > build/boot/hoof0.c
gc=""
for l in -lgc /usr/lib/*/libgc.so.1 /usr/local/lib/libgc.so.1 /usr/lib/libgc.so.1; do
  if echo 'void *GC_malloc(unsigned long); int main(void) { return !GC_malloc(8); }' \
      | $CC -x c -o build/boot/gc-test - -x none $l > /dev/null 2>&1; then gc="-DPONY2C_GC $l"; break; fi
done
[ -n "$gc" ] || echo "hoof0: no libgc found; nothing will be freed"
$CC -O2 -w -Iboot -o build/boot/hoof0 build/boot/hoof0.c boot/rt.c -lm $gc
export HOOF_BUILTIN="$(pwd)/lib/builtin"
echo "hoof1: hoof compiled by hoof0"
build/boot/hoof0 -O0 --path "$(pwd)/packages" -o build/boot/hoof1 src
echo "build/hoof: hoof compiled by hoof1"
build/boot/hoof1 --path "$(pwd)/packages" -o build/hoof.new src
mv build/hoof.new build/hoof
