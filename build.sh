#!/bin/sh
# Build hoof (build/hoof): with HOOF_BOOT if set, else a hoof built
# before (build/hoof itself), else with no Pony compiler at all (hawk:
# hoof translated to C by awk, boot/bootstrap.sh).  HOOF_BOOT is ponyc,
# hawk, or a command taking hoof's arguments (`-o OUT PACKAGE`): another
# hoof, or an interpreter running hoof's sources.  First the standard
# library, if it isn't here yet.
set -e
cd "$(dirname "$0")"
tools/fetch-stdlib
mkdir -p build
boot=${HOOF_BOOT:-}
if [ -z "$boot" ]; then
  if [ -x build/hoof ]; then boot=build/hoof; else boot=hawk; fi
fi
if [ "$boot" = hawk ]; then exec boot/bootstrap.sh; fi
case "$(basename "${boot%% *}")" in
  ponyc*)
    # ponyc, stripped, without its progress lines.
    $boot --strip src -o build -b hoof.new "$@" 2>&1 |
      grep -v "^Building\|^Generating\|^ Reachability\|^ Selector\|^Verifying\|^Writing\|^Linking\|^ Algebraic\|^ Data\|^ Function\|^ Descriptors\|^Optimising\|^ Code\|^Building builtin\|^Merging\|^Emitting" || true
    # That is ponyc's code: hoof compiles itself, for hoof's.
    test -x build/hoof.new
    HOOF_BUILTIN=$(pwd)/lib/builtin build/hoof.new --path "$(pwd)/ponyc-stdlib" -o build/hoof.2 src
    mv build/hoof.2 build/hoof.new
    ;;
  *)
    # (--path for a hoof from before ponyc-stdlib/ was looked in.)
    HOOF_BUILTIN=$(pwd)/lib/builtin $boot --path "$(pwd)/ponyc-stdlib" -o build/hoof.new "$@" src
    ;;
esac
test -x build/hoof.new
mv build/hoof.new build/hoof
