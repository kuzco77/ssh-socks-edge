APP_NAME := ssh-socks-edge
BUNDLE := build/$(APP_NAME).app
CONTENTS := $(BUNDLE)/Contents
EXECUTABLE := ssh-socks-edge-menubar
INSTALL_DIR := $(HOME)/Applications
MENUBAR_LABEL := local.ssh-socks-edge.menubar

.PHONY: app install uninstall run test clean

app: $(CONTENTS)/MacOS/$(EXECUTABLE)

# The CLI is copied in, not symlinked, so a bundle stays runnable after the
# working tree moves. Rebuild after editing bin/ssh-socks-edge.
$(CONTENTS)/MacOS/$(EXECUTABLE): menubar/main.swift menubar/Info.plist bin/ssh-socks-edge
	mkdir -p $(CONTENTS)/MacOS $(CONTENTS)/Resources
	cp menubar/Info.plist $(CONTENTS)/Info.plist
	cp bin/ssh-socks-edge $(CONTENTS)/Resources/ssh-socks-edge
	chmod +x $(CONTENTS)/Resources/ssh-socks-edge
	swiftc -O -framework AppKit -o $@ menubar/main.swift
	codesign --force --sign - $(BUNDLE)

# Quit before copying, then let launchd start the installed copy: it is the
# agent, not 'open', that has to own the process for KeepAlive to mean anything.
install: app
	mkdir -p $(INSTALL_DIR)
	osascript -e 'quit app "SSH SOCKS Edge"' >/dev/null 2>&1 || true
	for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x $(EXECUTABLE) >/dev/null || break; sleep 0.5; done
	rm -rf $(INSTALL_DIR)/$(APP_NAME).app
	cp -R $(BUNDLE) $(INSTALL_DIR)/
	SSH_SOCKS_MENUBAR_APP=$(INSTALL_DIR)/$(APP_NAME).app ./bin/ssh-socks-edge --keep-running on

uninstall:
	./bin/ssh-socks-edge --keep-running off >/dev/null 2>&1 || true
	launchctl bootout gui/`id -u`/$(MENUBAR_LABEL) 2>/dev/null || true
	osascript -e 'quit app "SSH SOCKS Edge"' 2>/dev/null || true
	rm -rf $(INSTALL_DIR)/$(APP_NAME).app

run: app
	open $(BUNDLE)

test:
	./tests/run.sh

clean:
	rm -rf build
