# Diskski — SwiftPM build + hand-assembled .app bundle.
#
# Personal settings (your bundle id, signing keychain) go in local.mk, which is gitignored:
#   BUNDLE_ID := com.example.diskski
#   DIST_KEYCHAIN := $(HOME)/Library/Keychains/my-signing.keychain-db
-include local.mk

NAME        := Diskski
BUNDLE_ID   ?= com.zikopoulos.diskski
VERSION     ?= $(shell cat VERSION 2>/dev/null || echo 0.0.0)
BUILD       := $(shell date +%Y%m%d%H%M)
CONFIG      := release
SPARKLE     := .build/artifacts/sparkle/Sparkle

BUILD_DIR   := .build/$(CONFIG)
DIST        := dist
APP         := $(DIST)/$(NAME).app
CONTENTS    := $(APP)/Contents

# A stable signature matters: Full Disk Access is tied to the app's signing identity, so an ad-hoc
# build (new signature every time) would lose the permission on every rebuild. Local builds use the
# "Apple Development" certificate in the login keychain (no extra password prompt). A build to hand
# to someone else comes from `make release` (Developer ID, below), into its own folder, so the
# installed dev build keeps its signature and its Full Disk Access grant.
DEV_CERT := $(shell security find-identity -v -p codesigning login.keychain 2>/dev/null | sed -n 's/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -1)
ifneq ($(DEV_CERT),)
CODESIGN_IDENTITY ?= $(DEV_CERT)
else
CODESIGN_IDENTITY ?= -
endif

INSTALL_DIR ?= $(HOME)/Applications

# Developer ID signing (`make release`). By default the first "Developer ID Application" identity in
# your keychain search list is used. To sign from a keychain kept outside the search list, set
# DIST_KEYCHAIN to its path and DIST_PW to a file holding its password (see scripts/distribution-keychain.sh).
DIST_KEYCHAIN ?=
DIST_PW       ?=
RELEASE_DIR   := $(DIST)/release
RELEASE_APP   := $(RELEASE_DIR)/$(NAME).app
RELEASE_ZIP   := $(RELEASE_DIR)/$(NAME)-$(VERSION).zip
export DIST_KEYCHAIN DIST_PW

.PHONY: all build bundle app run install test check report clean uninstall icon release notarize

all: app

app: SWIFT_FLAGS = -Xswiftc -DDISKSKI_DIAGNOSTICS

build:
	swift build -c $(CONFIG) --product $(NAME) $(SWIFT_FLAGS)

bundle: build
	@rm -rf "$(APP)"
	@mkdir -p "$(CONTENTS)/MacOS" "$(CONTENTS)/Resources"
	@cp "$(BUILD_DIR)/$(NAME)" "$(CONTENTS)/MacOS/$(NAME)"
	@sed -e 's/__NAME__/$(NAME)/g' -e 's/__BUNDLE_ID__/$(BUNDLE_ID)/g' \
	     -e 's/__VERSION__/$(VERSION)/g' -e 's/__BUILD__/$(BUILD)/g' \
	     Resources/Info.plist.in > "$(CONTENTS)/Info.plist"
	@printf 'APPL????' > "$(CONTENTS)/PkgInfo"
	@cp Resources/AppIcon.icns "$(CONTENTS)/Resources/AppIcon.icns"

	@mkdir -p "$(CONTENTS)/Frameworks"
	@ditto "$(SPARKLE)/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$(CONTENTS)/Frameworks/Sparkle.framework"
	@cp "$(SPARKLE)/LICENSE" "$(CONTENTS)/Resources/Sparkle-LICENSE.txt"

app: bundle
	@./scripts/sign-app.sh "$(APP)" --force $(if $(filter -,$(CODESIGN_IDENTITY)),,--options runtime) --timestamp=none --sign "$(CODESIGN_IDENTITY)"
	@echo "built $(APP) ($(VERSION), signed: $(CODESIGN_IDENTITY))"

# A Developer ID build for other Macs: tested, hardened runtime, secure timestamp, zipped the way
# Gatekeeper accepts (no AppleDouble files). Not notarized — `make notarize` does that, on request.
release: check
	@$(MAKE) --no-print-directory bundle APP="$(RELEASE_APP)" SWIFT_FLAGS="--arch arm64 --arch x86_64"
	@minimum="$$(plutil -extract LSMinimumSystemVersion raw "$(RELEASE_APP)/Contents/Info.plist")" && \
	for arch in arm64 x86_64; do \
	    target="$$(xcrun vtool -arch "$$arch" -show-build "$(RELEASE_APP)/Contents/MacOS/$(NAME)" | awk '/minos/ {print $$2}')"; \
	    test "$$target" = "$$minimum" || { echo "$$arch targets $$target but Info.plist requires $$minimum"; exit 1; }; \
	done
	@strip -S -x "$(RELEASE_APP)/Contents/MacOS/$(NAME)"
	@id="$$(./scripts/distribution-keychain.sh identity)" || exit 1; \
	./scripts/sign-app.sh "$(RELEASE_APP)" --force --options runtime --timestamp $(if $(DIST_KEYCHAIN),--keychain "$(DIST_KEYCHAIN)") --sign "$$id" && \
	echo "signed $(RELEASE_APP) with '$$id'"
	@codesign --verify --deep --strict --verbose=1 "$(RELEASE_APP)"
	@rm -f "$(RELEASE_ZIP)"
	@ditto -c -k --norsrc --noextattr --keepParent "$(RELEASE_APP)" "$(RELEASE_ZIP)"
	@echo "zipped → $(RELEASE_ZIP)"

# Sends the release zip to Apple and staples the ticket. Needs NOTARY_PROFILE (a notarytool keychain
# profile, e.g. `notary`). Uploads to Apple, so run it only when a release is really going out.
notarize:
	@[ -n "$(NOTARY_PROFILE)" ] || { echo "set NOTARY_PROFILE (e.g. NOTARY_PROFILE=notary)"; exit 1; }
	@[ -f "$(RELEASE_ZIP)" ] || { echo "no $(RELEASE_ZIP) — run 'make release' first"; exit 1; }
	xcrun notarytool submit "$(RELEASE_ZIP)" --keychain-profile "$(NOTARY_PROFILE)" --wait
	xcrun stapler staple "$(RELEASE_APP)"
	xcrun stapler validate "$(RELEASE_APP)"
	@rm -f "$(RELEASE_ZIP)"
	@ditto -c -k --norsrc --noextattr --keepParent "$(RELEASE_APP)" "$(RELEASE_ZIP)"
	@spctl -a -vv "$(RELEASE_APP)"

run: install
	@open "$(INSTALL_DIR)/$(NAME).app"

# Never install a build whose safety rules fail their tests.
install: check app
	-@pkill -x $(NAME) 2>/dev/null || true
	@mkdir -p "$(INSTALL_DIR)"
	@rm -rf "$(INSTALL_DIR)/$(NAME).app"
	@cp -R "$(APP)" "$(INSTALL_DIR)/"
	@echo "installed → $(INSTALL_DIR)/$(NAME).app"

test:
	@swift test

# The gate: warnings are errors, and every test passes.
check:
	@swift build --product Diskski -Xswiftc -warnings-as-errors
	@swift test -Xswiftc -warnings-as-errors

# Prints the Clean Up list for this Mac as text (for auditing the rules).
report:
	@"$(INSTALL_DIR)/$(NAME).app/Contents/MacOS/$(NAME)" --report | sed "s#$$HOME#~#"

icon:
	@swift scripts/make-icon.swift
	@iconutil -c icns Resources/AppIcon.iconset -o Resources/AppIcon.icns
	@echo "wrote Resources/AppIcon.icns"

clean:
	swift package clean
	@rm -rf "$(DIST)"

uninstall:
	-@pkill -x $(NAME) 2>/dev/null || true
	@rm -rf "$(INSTALL_DIR)/$(NAME).app"

# Package the existing signed build without rebuilding it or losing its stapled ticket.
DMGBUILD ?= dmgbuild
RELEASE_DMG := $(RELEASE_DIR)/$(NAME)-$(VERSION).dmg
.PHONY: dmg notarize-dmg
dmg:
	@codesign --verify --deep --strict "$(RELEASE_APP)"
	@test "$$(plutil -extract CFBundleShortVersionString raw "$(RELEASE_APP)/Contents/Info.plist")" = "$(VERSION)"
	swift scripts/dmg-background.swift "$(DIST)/installer"
	"$(DMGBUILD)" -s scripts/dmg-settings.py -D app="$(RELEASE_APP)" -D background="$(DIST)/installer.png" "$(NAME)" "$(RELEASE_DMG)"
	@id="$$(./scripts/distribution-keychain.sh identity)" || exit 1; \
	codesign --force --timestamp $(if $(DIST_KEYCHAIN),--keychain "$(DIST_KEYCHAIN)") --sign "$$id" "$(RELEASE_DMG)"
	@codesign --verify --strict "$(RELEASE_DMG)"
	@hdiutil verify "$(RELEASE_DMG)"
	@cd "$(RELEASE_DIR)" && shasum -a 256 "$(NAME)-$(VERSION).dmg" > "$(NAME)-$(VERSION).dmg.sha256"

notarize-dmg:
	@test -n "$(NOTARY_PROFILE)"
	xcrun notarytool submit "$(RELEASE_DMG)" --keychain-profile "$(NOTARY_PROFILE)" --wait
	xcrun stapler staple "$(RELEASE_DMG)"
	xcrun stapler validate "$(RELEASE_DMG)"
	spctl -a -t open --context context:primary-signature -vv "$(RELEASE_DMG)"
	@cd "$(RELEASE_DIR)" && shasum -a 256 "$(NAME)-$(VERSION).dmg" > "$(NAME)-$(VERSION).dmg.sha256"

# Generate the mirror's manifest from the final, stapled ZIP.
.PHONY: update-manifest
UPDATE_MANIFEST_TOOL ?= make_update_manifest.py
update-manifest:
	@xcrun stapler validate "$(RELEASE_APP)"
	@codesign --verify --deep --strict "$(RELEASE_APP)"
	@python3 -I "$(UPDATE_MANIFEST_TOOL)" --version "$(VERSION)" \
	    --build "$$(plutil -extract CFBundleVersion raw "$(RELEASE_APP)/Contents/Info.plist")" \
	    --min-os "$$(plutil -extract LSMinimumSystemVersion raw "$(RELEASE_APP)/Contents/Info.plist")" \
	    --changelog CHANGELOG.md --asset "$(RELEASE_ZIP):macos:sparkle" \
	    --sparkle-sign --sign-update "$(SPARKLE)/bin/sign_update" -o "$(RELEASE_DIR)/update.json"
	@swift scripts/verify-update.swift "$(RELEASE_DIR)"
