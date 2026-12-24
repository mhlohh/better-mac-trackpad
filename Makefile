APP_NAME := BetterMacTrackpad
DIST_DIR := dist
APP_BUNDLE := $(DIST_DIR)/$(APP_NAME).app
INSTALL_DIR := /Applications

.PHONY: build test app install clean diagnose

build:
	swift build -c release --arch arm64

test:
	swift test

app:
	./scripts/build-app.sh

install: app
	rm -rf "$(INSTALL_DIR)/$(APP_NAME).app"
	cp -R "$(APP_BUNDLE)" "$(INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed to $(INSTALL_DIR)/$(APP_NAME).app"

diagnose: build
	.build/arm64-apple-macosx/release/$(APP_NAME) --diagnose

clean:
	rm -rf .build $(DIST_DIR)
