#!/bin/sh
# Build hoof with ponyc, filtering ponyc's progress lines.
ponyc src -o build -b hoof "$@" 2>&1 | grep -v "^Building\|^Generating\|^ Reachability\|^ Selector\|^Verifying\|^Writing\|^Linking\|^ Algebraic\|^ Data\|^ Function\|^ Descriptors\|^Optimising\|^ Code\|^Building builtin"
test -x build/hoof
