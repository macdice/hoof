#!/bin/sh
# Build ponyc against apt.llvm.org's LLVM 23 (Ubuntu 24.04, x86_64)
# instead of the LLVM it vendors, which takes hours on two cores.  ponyc
# 0.78 pins LLVM 23.1.x; its patches are for ARM32, OpenBSD and clang's
# tools only.
#
#   tools/build-ponyc.sh [REF [DIR]]   (default 0.78.0, /tmp/ponyc-078)
#
# REF is a tag or branch (main: the rules follow it, see doc/rules-format.md).
#
# Needs root (apt) and network access to apt.llvm.org and github.com.
# The catch: Debian's LLVM CMake files link everything against
# libLLVM.so, and ponyc also links the static libraries, so ponyc
# aborts at start-up with duplicate options.  We use copies of those
# CMake files with the shared library taken out.
set -e
REF=${1:-0.78.0}
DIR=${2:-/tmp/ponyc-078}
L=/usr/lib/llvm-23

if [ ! -x $L/bin/llvm-config ]; then
  echo 'deb https://apt.llvm.org/noble/ llvm-toolchain-noble-23 main' \
    > /etc/apt/sources.list.d/llvm23.list
  curl -sf https://apt.llvm.org/llvm-snapshot.gpg.key \
    -o /etc/apt/trusted.gpg.d/apt.llvm.org.asc
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq llvm-23-dev \
    liblld-23-dev libclang-23-dev libclang-rt-23-dev libpolly-23-dev \
    clang-23 lld-23 libgtest-dev libbenchmark-dev
fi

[ -d "$DIR" ] || git clone -q --depth 1 --branch "$REF" \
  https://github.com/ponylang/ponyc "$DIR"
cd "$DIR"

# The two compiler-rt files ponyc's crt objects are built from: from the
# LLVM it pins (lib/llvm/source.json after 0.78.2, a submodule before),
# where it looks for them.
tag=$(grep -o 'llvmorg-[0-9.]*[0-9]' lib/llvm/source.json 2>/dev/null || echo llvmorg-23.1.3)
for d in lib/llvm/src/compiler-rt/lib/builtins build/libs/share/pony/compiler-rt-builtins; do
  mkdir -p $d
  for f in crtbegin.c crtend.c; do
    [ -f $d/$f ] || curl -sfL -o $d/$f \
      https://raw.githubusercontent.com/llvm/llvm-project/$tag/compiler-rt/lib/builtins/$f
  done
done

# build/libs: what lib/build-libs.cmake would have made.
mkdir -p build/libs/lib/cmake
ln -sfn $L/include build/libs/include
ln -sfn $L/bin build/libs/bin
ln -sfn $L/lib/clang build/libs/lib/clang
for f in $L/lib/libLLVM*.a $L/lib/liblld*.a $L/lib/libclang*.a; do
  ln -sf $f build/libs/lib/
done
for p in GTest benchmark; do
  ln -sfn /usr/lib/x86_64-linux-gnu/cmake/$p build/libs/lib/cmake/$p
done
c=build/libs/lib/cmake
for p in llvm clang lld; do rm -rf $c/$p; cp -r $L/lib/cmake/$p $c/$p; done
python3 - "$c" "$L" <<'EOF'
import glob, re, sys
c, L = sys.argv[1], sys.argv[2]
def edit(path, f):
    s = open(path).read(); open(path, "w").write(f(s))
static = sorted(p.split("/")[-1][3:-2] for p in glob.glob(L + "/lib/libLLVM*.a")
                if not re.search(r"libLLVM(BOLT|Exegesis)", p))
def links(s, repl):
    def fix(m):
        out = []
        for i in m.group(1).split(";"):
            if i == "LLVM": out += repl
            elif i: out.append(i)
        return 'INTERFACE_LINK_LIBRARIES "' + ";".join(out) + '"'
    return re.sub(r'INTERFACE_LINK_LIBRARIES "([^"]*)"', fix, s)
prefix = lambda s: re.sub(r'(if\(_IMPORT_PREFIX STREQUAL "/"\)\n\s*set\(_IMPORT_PREFIX ""\)\nendif\(\))',
                          r'\1\nset(_IMPORT_PREFIX "%s")' % L, s)
edit(c + "/llvm/LLVMConfig.cmake", lambda s: re.sub(
    r'# Compute the installation prefix.*?\n((?:get_filename_component\(LLVM_INSTALL_PREFIX[^\n]*\n)+)',
    'set(LLVM_INSTALL_PREFIX "%s")\n' % L, s, flags=re.S)
    .replace("set(LLVM_LINK_LLVM_DYLIB ON)", "set(LLVM_LINK_LLVM_DYLIB OFF)")
    .replace('set(LLVM_CMAKE_DIR "${LLVM_INSTALL_PREFIX}/lib/cmake/llvm")',
             'set(LLVM_CMAKE_DIR "${CMAKE_CURRENT_LIST_DIR}")'))
edit(c + "/clang/ClangConfig.cmake",
     lambda s: s.replace('set(CLANG_LINK_CLANG_DYLIB "ON")', 'set(CLANG_LINK_CLANG_DYLIB "OFF")'))
edit(c + "/llvm/LLVMExports.cmake", lambda s: links(prefix(s), []))
for p in ["/clang/ClangTargets.cmake", "/lld/LLDTargets.cmake"]:
    edit(c + p, lambda s: links(prefix(s), static))
EOF

rm -rf build/build_release
cmake --preset release -DCMAKE_C_COMPILER=clang-23 -DCMAKE_CXX_COMPILER=clang++-23 >/dev/null
cmake --build --preset release -j"$(nproc)" --target ponyc
build/release/ponyc --version
