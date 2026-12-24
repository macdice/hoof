#!/bin/sh
# Build hoof with ponyc 0.78.2 (stripped), filtering ponyc's progress lines.
ponyc --strip src -o build -b hoof "$@" 2>&1 | grep -v "^Building\|^Generating\|^ Reachability\|^ Selector\|^Verifying\|^Writing\|^Linking\|^ Algebraic\|^ Data\|^ Function\|^ Descriptors\|^Optimising\|^ Code\|^Building builtin"
test -x build/hoof
