# Build karabiner.json, which Karabiner-Elements reads, from karabiner.jsonnet.
# Indented as Karabiner-Elements writes it.

all: karabiner.json

karabiner.json: karabiner.jsonnet
	jsonnet -S -e "std.manifestJsonEx(import '$<', '    ')" >$@.tmp || { rm -f $@.tmp; false; }
	mv -f $@.tmp $@

fmt:
	jsonnetfmt -i karabiner.jsonnet

.PHONY: all fmt
