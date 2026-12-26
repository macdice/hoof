#!/bin/sh
# Build hoof (build/hoof) with some Pony compiler: HOOF_BOOT if set, else
# a hoof built before (build/hoof itself), else ponyc from PATH.
# HOOF_BOOT is either ponyc, awk (no Pony compiler at all: hoof
# translated to C, boot/bootstrap.sh), or a command taking hoof's
# arguments (`-o OUT PACKAGE`): another hoof, or an interpreter running
# hoof's sources.  First the standard library, if it isn't here yet.
set -e
cd "$(dirname "$0")"
tools/fetch-packages
mkdir -p build
boot=${HOOF_BOOT:-}
if [ "$boot" = awk ]; then exec boot/bootstrap.sh; fi
if [ -z "$boot" ]; then
  if [ -x build/hoof ]; then boot=build/hoof
  elif command -v ponyc > /dev/null; then boot=ponyc
  else echo "build.sh: no Pony compiler: set HOOF_BOOT" >&2; exit 1
  fi
fi
case "$(basename "${boot%% *}")" in
  ponyc*)
    # ponyc, stripped, without its progress lines.
    $boot --strip src -o build -b hoof.new "$@" 2>&1 |
      grep -v "^Building\|^Generating\|^ Reachability\|^ Selector\|^Verifying\|^Writing\|^Linking\|^ Algebraic\|^ Data\|^ Function\|^ Descriptors\|^Optimising\|^ Code\|^Building builtin\|^Merging\|^Emitting" || true
    ;;
  *)
    # (--path for a hoof from before packages/ was looked in.)
    HOOF_BUILTIN=$(pwd)/lib/builtin $boot --path "$(pwd)/packages" -o build/hoof.new "$@" src
    ;;
esac
test -x build/hoof.new
mv build/hoof.new build/hoof
