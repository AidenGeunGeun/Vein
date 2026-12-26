# `make` builds the engine's command and, beside it, the metallib holding every module's shaders.
# `make app` builds Vein.app and the link through which it is the command `vein`.
# `make person` builds the command build/bin/person: the app, and the Mac that it pretends around it.
# `make dmg` builds the disk image that a stranger downloads.
# `make quick` is for every edit, 10 s. `make full` is for before a release only, 2 min.
BLOOD := $(or $(shell command -v blood),$(HOME)/.blood/bin/blood)
# Fast maths is safe while no kernel makes or tests an infinity or NaN: start maxima from a finite number, clamp exponents.
METAL := xcrun metal -std=metal4.0 -mmacosx-version-min=26.0 -fmetal-math-mode=fast -Wall -Iengine -MMD -MP
AIR := $(patsubst engine/%.metal,build/air/%.air,$(shell find engine -name '*.metal'))

APP := build/Vein.app/Contents
# A released Vein updates itself. With UPDATES=app/Updates.plist it gets Sparkle, which does that, and what Sparkle has to know.
SPARKLE := https://github.com/sparkle-project/Sparkle/releases/download/2.11.1/Sparkle-2.11.1.tar.xz
SPARKLE_SHA256 := d1ab0b72bb04127d1bc3c530a65521a69399149c772d18937e4b5a18a73ade98
SPARKLE_CODE := $(APP)/Frameworks/Sparkle.framework/Versions/B
# Signs with the first identity of the keychain, so that macOS keeps the permissions given to the app from build to build. Without
# any the app works too, but macOS asks anew after every build. Another one: make app IDENTITY='Developer ID Application: ...'
IDENTITY = $(or $(shell security find-identity -v -p codesigning | sed -n '1s/.*"\(.*\)"/\1/p'),-)

.PHONY: all vein app person dmg quick full clean
all: vein build/vein.metallib

vein:
	@mkdir -p build
	$(BLOOD) build vein.main -o build/vein

app: build/vein.metallib $(APP)/Resources/Assets.car $(if $(UPDATES),build/sparkle/bin)
	@mkdir -p $(APP)/MacOS $(APP)/Helpers $(APP)/Resources build/bin
	$(BLOOD) build app.main -o $(APP)/MacOS/Vein
	cp app/Info.plist $(APP)/
	# An app that is opened from its image takes an installed one with the same number for itself, and only one with a higher number is newer.
	plutil -replace CFBundleVersion -string "$$(date -u +%Y.%-m%d.%-H%M)" $(APP)/Info.plist
	cp -R LICENSE NOTICES.md tools/LICENSE-Apache-2.0.txt build/vein.metallib app/Fonts app/disk-image/field.svg app/disk-image/applications.svg app/heartbeat.wav $(APP)/Resources/
	# The command: the same program under a name of its own, by which it knows that it is not to open the app.
	ln -sf ../MacOS/Vein $(APP)/Helpers/vein
	rm -rf $(APP)/Frameworks $(APP)/Resources/Sparkle-LICENSE
ifdef UPDATES
	/usr/libexec/PlistBuddy -c 'Merge $(UPDATES)' $(APP)/Info.plist
	cp build/sparkle/LICENSE $(APP)/Resources/Sparkle-LICENSE
	ditto build/sparkle/Sparkle.framework $(APP)/Frameworks/Sparkle.framework
	codesign --force --options runtime --sign '$(IDENTITY)' $(SPARKLE_CODE)/Autoupdate $(SPARKLE_CODE)/Updater.app $(APP)/Frameworks/Sparkle.framework
endif
	codesign --force --options runtime --entitlements app/Vein.entitlements --sign '$(IDENTITY)' build/Vein.app
	ln -sf ../Vein.app/Contents/Helpers/vein build/bin/vein

person: app build/person.dylib
	ln -sf ../../tools/person/person.py build/bin/person
build/person.dylib: $(wildcard tools/person/*.m tools/person/*.h)
	clang -dynamiclib -fobjc-arc -Wall $(addprefix -framework ,AppKit AVFoundation AudioToolbox CoreAudio CoreMedia CoreML IOKit UniformTypeIdentifiers) \
		$(filter %.m,$^) -o $@

# tools/release.sh signs the image and has Apple check it.
dmg: app
	sips -s format png app/disk-image/field.svg --out build/field.png > /dev/null
	sips -s format png -Z 2400 app/disk-image/field.svg --out build/field@2x.png > /dev/null
	uvx --with pyobjc-framework-Cocoa==13.1 dmgbuild@2.0.0 -s app/disk-image/layout.py Vein build/Vein.dmg

quick: build/vein.metallib
	$(BLOOD) check && $(BLOOD) lint && $(BLOOD) test --skip-tag slow

# The speech sets are fetched once: CONTRIBUTING.md, "Two kinds of checks".
full: all
	$(BLOOD) check && $(BLOOD) lint && $(BLOOD) test
	PYTHONPATH=tools uv run --project tools python -m eval.full speech

# The icon and the colours of the window, in light and dark.
ASSETS := app/Vein.icon app/Assets.xcassets
$(APP)/Resources/Assets.car: $(shell find $(ASSETS) -type f)
	@mkdir -p $(@D)
	# The first actool leaves a helper in its folder, and once that folder is gone every other one fails.
	cd / && xcrun actool $(ASSETS:%=$(CURDIR)/%) --compile $(CURDIR)/$(@D) --app-icon Vein --platform macosx --minimum-deployment-target 26.0 \
		--output-partial-info-plist $(CURDIR)/build/assets.plist > /dev/null

# Without what only programs in a sandbox and developers need, and without the languages that Vein does not speak.
build/sparkle/bin: Makefile
	rm -rf build/sparkle && mkdir -p build/sparkle
	curl -fsSL $(SPARKLE) -o build/sparkle.tar.xz
	echo '$(SPARKLE_SHA256)  build/sparkle.tar.xz' | shasum -a 256 -c - > /dev/null
	tar -xf build/sparkle.tar.xz -C build/sparkle && rm build/sparkle.tar.xz
	cd build/sparkle/Sparkle.framework && rm -rf XPCServices Headers PrivateHeaders Modules Versions/B/XPCServices Versions/B/Headers \
		Versions/B/PrivateHeaders Versions/B/Modules && find Versions/B/Resources -name '*.lproj' ! -name Base.lproj -prune -exec rm -rf {} +
	touch $@

build/vein.metallib: $(AIR)
	xcrun metallib $^ -o $@

build/air/%.air: engine/%.metal Makefile
	@mkdir -p $(@D)
	$(METAL) -c $< -o $@

clean:
	rm -rf build

-include $(AIR:.air=.d)
