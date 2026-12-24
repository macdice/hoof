#!/bin/sh
# Translate every corpus program with hoof and compare with Shanks's parse.
rm -f /tmp/sx/differ.txt
cd /tmp/hoof-oracle-cases-main
for c in $(cat /tmp/sx/cases.txt); do /tmp/sa/rules-ast $c/main.pony > /tmp/sx/hoof/$c.sx 2>/dev/null; done
cd /tmp/sx
same=0; differ=0
for c in $(cat cases.txt); do
  grep -q "parse error" shanks/$c.sx && continue
  sed "s/\\\\'/'/g; s/\\\\#/%/g" shanks/$c.sx > /tmp/sx/s.tmp
  cp /tmp/sx/s.tmp shanks-n/$c.sx 2>/dev/null || { mkdir -p shanks-n; cp /tmp/sx/s.tmp shanks-n/$c.sx; }
  if cmp -s shanks-n/$c.sx hoof/$c.sx; then same=$((same+1)); else differ=$((differ+1)); echo $c >> /tmp/sx/differ.txt; fi
done
echo "same $same differ $differ"
