# hoof: a Pony compiler written in Pony.

build/hoof: $(shell find src -name '*.pony')
	./build.sh

# The language server, for editors.
lsp: build/hoof-lsp
build/hoof-lsp: build/hoof $(shell find lsp src -name '*.pony')
	./build/hoof -o build/hoof-lsp lsp

# The capability rules, from the shared rule file (with the converter
# built by hoof itself, unchecked).
rules: build/hoof spec/pony-0.78.2/pony-0.78.2.rules rules/hoof.host
	./build/hoof --unchecked --emit exe -o build/rules2pony tools/rules2pony
	cat rules/hoof.host spec/pony-0.78.2/pony-0.78.2.rules | ./build/rules2pony > build/cap_rules.pony
	mv build/cap_rules.pony src/sema/cap_rules.pony

test: build/hoof
	./run-tests
	./run-checks
	./run-parse
	./run-rules

.PHONY: test rules lsp
