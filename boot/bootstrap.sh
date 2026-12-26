#!/bin/sh
# boot/bootstrap.sh: hawk, the hoof/awk bootstrapper: build hoof with no
# Pony compiler, from POSIX awk and a C compiler (what ./build.sh does
# when given no compiler).
#
#   hawk   hoof's sources translated to C by boot/pony2c.awk, compiled
#          with boot/rt.c and boot/gc.c (slow, untyped, but a compiler)
#   build/hoof  hoof compiled by hawk: the same, byte for byte, as hoof
#          built by any other route (tools/self-host checks)
#
# AWK and CC choose the tools.
set -e
cd "$(dirname "$0")/.."
AWK=${AWK:-awk}
CC=${CC:-cc}
tools/fetch-stdlib
mkdir -p build/boot
files="$(find src -name '*.pony' | sort) $(ls ponyc-stdlib/collections/*.pony | grep -v _test)
  boot/lib/files/files.pony boot/lib/time/time.pony"
echo "hawk: hoof in C, by boot/pony2c.awk"
LC_ALL=C $AWK -f boot/pony2c.awk boot/rt.c $files > build/boot/hawk.c
$CC -O2 -w -Iboot -o build/boot/hawk build/boot/hawk.c boot/rt.c boot/gc.c -lm
export HOOF_BUILTIN="$(pwd)/lib/builtin"
echo "build/hoof: hoof compiled by hawk"
build/boot/hawk --path "$(pwd)/ponyc-stdlib" -o build/hoof.new src
mv build/hoof.new build/hoof
