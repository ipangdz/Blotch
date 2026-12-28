SHELL := /bin/sh
BLOOD := .build/toolchain/blood
APP := dist/Blotch.app
BIN := $(APP)/Contents/MacOS/Blotch
PROBE_APP := .build/tests/Blotch.app
PROBE := $(PROBE_APP)/Contents/MacOS/Blotch
SRC := $(wildcard src/*.m src/*.h src/*.blood assets/* extension/* tools/*.c tools/*.m)
.PHONY: all setup check test probe bench power live icon
all: $(BIN)
setup:
	sh tools/setup.sh
$(BLOOD):
	sh tools/setup.sh
icon:
	sh tools/icon.sh
PACKAGE_INPUTS := $(SRC) LICENSE Makefile tools/setup.sh tools/package.sh tools/embed-updater.sh tools/sparkle.sh $(BLOOD)
$(BIN): $(PACKAGE_INPUTS)
	APP="$(APP)" sh tools/package.sh
$(PROBE): $(PACKAGE_INPUTS) tests/Probe.m
	APP="$(PROBE_APP)" sh tools/package.sh --probes
CHECK_FLAGS := -Wall -Wextra -Werror -Wno-unused-parameter -Wno-deprecated-declarations -fsyntax-only
check: $(BLOOD)
	cd src && ../$(BLOOD) check
	xcrun clang $(CHECK_FLAGS) -Wshadow -fobjc-arc src/*.m tools/AgentBridge.m tools/DiskArt.m
	xcrun clang $(CHECK_FLAGS) -Wshadow tools/BrowserHost.c
	xcrun clang $(CHECK_FLAGS) -fobjc-arc -DBLOTCH_PROBES=1 -Isrc tests/Probe.m
	xcrun swiftc -typecheck tools/import-preview.swift
	for script in tools/*.sh; do sh -n "$$script" || exit 1; done
	node --check extension/content.js && node --check extension/background.js
	node --check assets/Music.js
test: check $(PROBE) music
	cd src && BLOOD_NO_VERDICT_CACHE=1 ../$(BLOOD) test
	node tests/browser.js
	node tests/music-filter.js
	node tests/video.js
	node tests/covers.js
	codesign --verify --deep --strict $(PROBE_APP)
probe: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe
live: $(PROBE)
	$(PROBE) --live-check
bench: $(PROBE)
	APP="$(PROBE_APP)" python3 tests/bench.py
power: $(PROBE) .build/silent.wav
	mkdir -p .build/evidence
	$(PROBE) --probe --power-check
	APP="$(PROBE_APP)" python3 tests/playback-bench.py --lifetime

.PHONY: spaces host media
spaces: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --spaces-check
host: $(PROBE)
	APP="$(PROBE_APP)" python3 tests/browser-host.py
media: $(PROBE)
	APP="$(PROBE_APP)" sh tests/live-media.sh
.PHONY: offline music music-site
.build/silent.wav:
	mkdir -p .build
	python3 -c 'import wave; w=wave.open(".build/silent.wav","wb"); w.setparams((1,2,8000,0,"NONE","")); w.writeframes(bytes(160000)); w.close()'
offline: $(PROBE) .build/silent.wav
	cp .build/silent.wav .build/second-silent.wav
	$(PROBE) --offline-check

music: $(PROBE) .build/silent.wav
	mkdir -p .build/evidence
	$(PROBE) --probe --song-route-check --early-collapse --stall-once
	$(PROBE) --probe --song-route-check
	$(PROBE) --probe --song-route-check --independent-player
	$(PROBE) --probe --song-route-check --independent-player --notch
	$(PROBE) --probe --tray-check
	$(PROBE) --probe --intro-check
	$(PROBE) --probe --filter-local-check

# Network opt-in. The test uses a muted calibration sweep.
music-site: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --song-site-check

.PHONY: layout
layout: probe
	xcrun swift tests/layout.swift

.PHONY: covers presentation contrast
covers: $(PROBE)
	mkdir -p .build/evidence
	node tests/covers.js
	$(PROBE) --probe --cover-check
	xcrun swift tests/covers.swift

presentation: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --panel-check
	$(PROBE) --probe --panel-check --regular
	xcrun swift tests/presentation.swift notes regular

contrast: $(PROBE)
	mkdir -p .build/evidence
	for flags in "" "--notch" "--regular" "--regular --notch"; do \
		$(PROBE) --probe --contrast-check $$flags || exit 1; \
	done
	xcrun swift tests/contrast.swift

.PHONY: shortcuts
shortcuts: $(PROBE)
	mkdir -p .build/evidence
	for phase in save read; do $(PROBE) --probe --shortcut-check --$$phase-style || exit 1; done
	$(PROBE) --probe --compact-cover-check
	xcrun swift tests/shortcuts.swift

.PHONY: corners
corners: $(PROBE)
	mkdir -p .build/evidence
	for phase in save read; do $(PROBE) --probe --corners-check --$$phase-style || exit 1; done
	xcrun swift tests/corners.swift

.PHONY: wave wave-prefs
wave-prefs: $(PROBE)
	mkdir -p .build/evidence
	for phase in save read; do $(PROBE) --probe --$$phase-style || exit 1; done
wave: $(PROBE) wave-prefs
	mkdir -p .build/evidence
	python3 tests/meter.py
	$(PROBE) --wave-check
	xcrun swift tests/wave.swift

# Explicit hardware test. Launch the bundle so the macOS prompt names Blotch.
.PHONY: wave-output
wave-output: $(PROBE)
	mkdir -p .build/evidence
	python3 tests/meter.py
	: > .build/wave-output.log
	open -g -n -W --stdout "$(CURDIR)/.build/wave-output.log" --stderr "$(CURDIR)/.build/wave-output.err" $(PROBE_APP) --args --wave-output-check
	cat .build/wave-output.log
	grep -q 'PASS  switching off system audio' .build/wave-output.log
	! grep -q FAIL .build/wave-output.log
	xcrun swift tests/wave.swift --output

.PHONY: agents
agents: $(PROBE)
	mkdir -p .build/evidence
	python3 tests/agent-helper.py "$(PROBE_APP)/Contents/MacOS/BlotchAgent"
	for phase in save read; do $(PROBE) --probe --bridge-check --$$phase-style || exit 1; done
	xcrun swift tests/permissions.swift

.PHONY: catalog
catalog: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --catalog-check
	$(PROBE) --probe --group-check
	$(PROBE) --probe --filter-check

.PHONY: activities
activities: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --activity-check
	$(PROBE) --probe --activity-check --notch

.PHONY: devices
devices: $(PROBE)
	$(PROBE) --probe --devices-check

# Explicit network check using a muted spoken video, outside of the offline suite.
.PHONY: player
player: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --player-check
	$(PROBE) --probe --player-check --rejection-check

.PHONY: experience
experience: $(PROBE)
	mkdir -p .build/evidence
	for phase in save restore; do $(PROBE) --probe --placement-check --$$phase || exit 1; done
	$(PROBE) --probe --experience-check
	$(PROBE) --probe --timing-check
	$(PROBE) --probe --navigation-check
	$(PROBE) --probe --widget-check
	$(PROBE) --probe --echo-check

.PHONY: settings
settings: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --settings-check
	$(PROBE) --probe --find-setting-check
	xcrun swift tests/settings.swift

.PHONY: video
video: $(PROBE)
	mkdir -p .build/evidence
	ffmpeg -nostdin -v error -y -f lavfi -i mandelbrot=size=640x360:rate=24 -t 5 -an -c:v libx264 -preset veryfast -pix_fmt yuv420p .build/video-test.mp4
	APP="$(PROBE_APP)" xcrun swift tests/video.swift

.PHONY: video-window
video-window: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --window-video-check

.PHONY: features
features: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --features-check
	$(PROBE) --probe --idle-check

.PHONY: wave-motion
wave-motion: $(PROBE)
	mkdir -p .build/evidence/movement
	python3 tests/meter.py
	cp ".build/Level check.wav" ".build/Studio session — Design.wav"
	$(PROBE) --probe --wave-motion
	ffmpeg -nostdin -v error -y -framerate 24 -start_number 4 -i .build/evidence/movement/%03d.png -filter_complex "split[a][b];[a]palettegen[p];[b][p]paletteuse" -loop 0 .build/evidence/wave-motion.gif

.PHONY: song-motion
song-motion: $(PROBE)
	mkdir -p .build/evidence/song-motion
	$(PROBE) --probe --song-motion --inset
	$(PROBE) --probe --song-motion
	ffmpeg -nostdin -loglevel error -y -framerate 30 -i .build/evidence/song-motion/%03d.jpg -an -c:v libx264 -pix_fmt yuv420p -crf 16 -movflags +faststart .build/evidence/song-motion.mp4

.PHONY: welcome dmg channel update-test
welcome: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --welcome-check

.PHONY: preview
preview: $(PROBE)
	mkdir -p .build/evidence
	$(PROBE) --probe --preview-check
	xcrun swift tests/preview.swift

update-test:
	python3 tests/update.py

VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' assets/Info.plist)
dmg: $(BIN)
	sh tools/dmg.sh "$(APP)" "dist/Blotch-$(VERSION)-arm64.dmg"

# Build stamps cannot capture release environment values. Always package
# the release in its own location so builds cannot inherit a stale channel.
channel: $(BLOOD)
	@test -n "$(BLOTCH_FEED_URL)" && test -n "$(BLOTCH_PUBLIC_KEY)" && test -n "$(BLOTCH_IDENTITY)" || { echo "See docs/Release.md for the channel settings."; exit 1; }
	APP=".build/channel/Blotch.app" sh tools/package.sh
	sh tools/dmg.sh ".build/channel/Blotch.app" ".build/channel/Blotch-$(VERSION)-arm64.dmg"
