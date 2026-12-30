GODOT ?= godot
export GODOT

.PHONY: all run

all:
	git submodule update --init native/godot-cpp
	native/build.sh
	tools/import.sh

run:
	"$(GODOT)" --path "$(CURDIR)"
