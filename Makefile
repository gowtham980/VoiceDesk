APP=.build/VoiceDesk.app
bundle:
	swift build -c release
	mkdir -p $(APP)/Contents/MacOS
	cp "$(shell swift build -c release --show-bin-path)/VoiceDesk" $(APP)/Contents/MacOS/
	cp Info.plist $(APP)/Contents/
	codesign --force --sign - $(APP)
	codesign --verify --strict $(APP)

# Explicit opt-in only. Keep the preview and provisioned build separate.
PROTECTED=.build/protected/VoiceDesk.app
.PHONY: protected
protected:
	@test -n "$(IDENTITY)" && test "$(IDENTITY)" != "-" && test -f "$(PROFILE)" && test -f "$(ENTITLEMENTS)" || { echo "Require IDENTITY, macOS PROFILE and ENTITLEMENTS"; exit 1; }
	swift build -c release
	mkdir -p $(PROTECTED)/Contents/MacOS
	cp "$$(swift build -c release --show-bin-path)/VoiceDesk" $(PROTECTED)/Contents/MacOS/
	cp Info.plist $(PROTECTED)/Contents/
	cp "$(PROFILE)" $(PROTECTED)/Contents/embedded.provisionprofile
	codesign --force --sign "$(IDENTITY)" --entitlements "$(ENTITLEMENTS)" $(PROTECTED)
	codesign --verify --strict $(PROTECTED)
	$(PROTECTED)/Contents/MacOS/VoiceDesk --check-protected-signing

LOCAL=.build/local/VoiceDesk.app
.PHONY: local local-sign
local: local-sign
	$(LOCAL)/Contents/MacOS/VoiceDesk --check-local-keychain

local-sign:
	@test -n "$(IDENTITY)" && test "$(IDENTITY)" != "-" || { echo "Require Apple Development IDENTITY"; exit 1; }
	swift build --scratch-path .build/local -c release -Xswiftc -DLOCAL_LOGIN_KEYCHAIN
	mkdir -p $(LOCAL)/Contents/MacOS
	cp "$$(swift build --scratch-path .build/local -c release --show-bin-path)/VoiceDesk" $(LOCAL)/Contents/MacOS/
	cp Info.plist $(LOCAL)/Contents/
	codesign --force --options runtime --sign "$(IDENTITY)" $(LOCAL)
	codesign --verify --strict $(LOCAL)
