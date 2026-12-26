#!/bin/sh
# boot/bootstrap.sh: build hoof with no Pony compiler, from POSIX awk and
# a C compiler (what ./build.sh does when given no compiler).
#
#   hoof0  hoof's sources translated to C by boot/pony2c.awk, compiled
#          with boot/rt.c and boot/gc.c (slow, untyped, but a compiler)
#   build/hoof  hoof compiled by hoof0: the same, byte for byte, as hoof
#          built by any other route (tools/self-host checks)
#
# AWK and CC choose the tools.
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
$CC -O2 -w -Iboot -o build/boot/hoof0 build/boot/hoof0.c boot/rt.c boot/gc.c -lm
export HOOF_BUILTIN="$(pwd)/lib/builtin"
echo "build/hoof: hoof compiled by hoof0"
build/boot/hoof0 --path "$(pwd)/packages" -o build/hoof.new src
mv build/hoof.new build/hoof
