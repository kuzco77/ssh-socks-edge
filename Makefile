APP_NAME := ssh-socks-edge
BUNDLE := build/$(APP_NAME).app
CONTENTS := $(BUNDLE)/Contents
EXECUTABLE := ssh-socks-edge-menubar
INSTALL_DIR := $(HOME)/Applications

.PHONY: app install uninstall run test clean

app: $(CONTENTS)/MacOS/$(EXECUTABLE)

# The CLI is copied in, not symlinked, so a bundle stays runnable after the
# working tree moves. Rebuild after editing bin/ssh-socks-edge.
$(CONTENTS)/MacOS/$(EXECUTABLE): menubar/main.swift menubar/Info.plist bin/ssh-socks-edge
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources
	cp menubar/Info.plist $(CONTENTS)/Info.plist
	cp bin/ssh-socks-edge $(CONTENTS)/Resources/ssh-socks-edge
	chmod +x $(CONTENTS)/Resources/ssh-socks-edge
	swiftc -O -framework AppKit -framework ServiceManagement -o $@ menubar/main.swift
	codesign --force --sign - $(BUNDLE)

install: app
	mkdir -p $(INSTALL_DIR)
	rm -rf $(INSTALL_DIR)/$(APP_NAME).app
	cp -R $(BUNDLE) $(INSTALL_DIR)/
	open $(INSTALL_DIR)/$(APP_NAME).app

uninstall:
	osascript -e 'quit app "SSH SOCKS Edge"' 2>/dev/null || true
	rm -rf $(INSTALL_DIR)/$(APP_NAME).app

run: app
	open $(BUNDLE)

test:
	./tests/run.sh

clean:
	rm -rf build
