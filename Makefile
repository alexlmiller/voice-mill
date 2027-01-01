-include .local/local.mk
UDID ?=
SIM_DEST = $(if $(UDID),platform=iOS Simulator$(comma)id=$(UDID),generic/platform=iOS Simulator)
comma := ,
SMART = Shared/SmartClean.swift Shared/SmartLists.swift Shared/SmartProse.swift Keyboard/SpokenRepair.swift
CORRECTION = Shared/Correction.swift Shared/SpokenNumbers.swift
RELEASE_XCCONFIG = $(if $(wildcard .local/release.xcconfig),-xcconfig .local/release.xcconfig,)
EXPORT_PLIST ?= $(if $(wildcard .local/Export-TestFlight.plist),.local/Export-TestFlight.plist,Tools/Export.plist)
DUO_EXPORT_PLIST ?= .local/Export-Duo.plist
# Resolve on first use only. Cleanup and documentation checks need no build directory.
resolve_storage = $(shell path="$$(python3 scripts/apple-storage.py root)" && echo "$$path")
STORAGE = $(if $(storage_path),,$(eval storage_path := $$(resolve_storage)))$(or $(storage_path),$(error Cannot locate build storage))
.DEFAULT_GOAL := sim
ifdef DERIVED_DATA
sim fixture archive personal-archive mac-build mac-release mac-archive: | storage-check
else
DERIVED_DATA = $(STORAGE)/dd
endif
BUILD = xcodebuild -quiet -project VoiceMill.xcodeproj -scheme VoiceMill -jobs 5 -derivedDataPath "$(DERIVED_DATA)"
.PHONY: sim archive personal-archive export duo-export duo-verify testflight-export test privacy-check
sim:
	$(BUILD) -configuration Debug -destination '$(SIM_DEST)' build
archive: check-context
	@! grep -Eq 'audio-test\.wav|apple-trace\.txt' VoiceMill.xcodeproj/project.pbxproj || { echo "Regenerate the project without the audio fixture"; exit 1; }
	$(BUILD) $(RELEASE_XCCONFIG) -configuration Release -destination 'generic/platform=iOS' -archivePath .build/VoiceMill.xcarchive archive
personal-archive: check-context
	@test -f .local/personal.xcconfig || { echo "Create .local/personal.xcconfig first (see README.md)"; exit 1; }
	@! grep -Eq 'audio-test\.wav|apple-trace\.txt' VoiceMill.xcodeproj/project.pbxproj || { echo "Regenerate the project without the audio fixture"; exit 1; }
	$(BUILD) -xcconfig .local/personal.xcconfig -configuration Release -destination 'generic/platform=iOS' -archivePath .build/VoiceMillPersonal.xcarchive archive
export:
	xcodebuild -exportArchive -archivePath .build/VoiceMill.xcarchive -exportPath .build/export -exportOptionsPlist $(EXPORT_PLIST)
duo-export:
	@test -f "$(DUO_EXPORT_PLIST)" || { echo "Missing $(DUO_EXPORT_PLIST)"; exit 1; }
	python3 -B Tools/verify-duo.py .build/VoiceMillPersonal.xcarchive --options "$(DUO_EXPORT_PLIST)"
	xcodebuild -exportArchive -archivePath .build/VoiceMillPersonal.xcarchive -exportPath .build/duo-export -exportOptionsPlist "$(DUO_EXPORT_PLIST)"
	$(MAKE) duo-verify
duo-verify:
	python3 -B Tools/verify-duo.py .build/duo-export/VoiceMill.ipa
testflight-export:
	python3 -B Tools/testflight.py
privacy-check:
	python3 -B Tools/check-privacy.py
.PHONY: meeting-test
meeting-test:
	swiftc -module-cache-path "$(STORAGE)/mac-cache" Meetings/MeetingTurn.swift Tests/MeetingReviewTests.swift -o "$(STORAGE)/meeting-tests"
	"$(STORAGE)/meeting-tests"

.PHONY: dictation-test
dictation-test: check-context
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Keyboard/SpokenRepair.swift Tests/SpokenRepairTests.swift -o "$(STORAGE)/repair-tests"
	"$(STORAGE)/repair-tests"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex -D FORMAT_CONTEXT_ONLY Shared/Feedback.swift $(CORRECTION) Keyboard/EnglishContext.swift $(SMART) Shared/Formatting/FormattingStyle.swift Shared/Formatting/SpokenCommands.swift Keyboard/DictationCleanup.swift Tests/DictationCleanupTests.swift -o "$(STORAGE)/dictation-tests"
	"$(STORAGE)/dictation-tests"

.PHONY: smart-test
smart-test: | storage-check
	for name in SmartLists SmartProse; do \
	  swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/$$name.swift Tests/$${name}Tests.swift -o "$(STORAGE)/$$name" && "$(STORAGE)/$$name" || exit 1; \
	done

test: smart-test report-test telemetry-test meeting-test dictation-test
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Tests/main.swift -o "$(STORAGE)/check"
	"$(STORAGE)/check"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Keyboard/Conventions.swift Tests/ConventionTests.swift -o "$(STORAGE)/conventions"
	"$(STORAGE)/conventions"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Keyboard/InlineDraft.swift Tests/DraftTests.swift -o "$(STORAGE)/drafts"
	"$(STORAGE)/drafts"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/ModelStore.swift App/ModelInstaller.swift Tests/ModelStoreTests.swift -o "$(STORAGE)/model-store-tests"
	"$(STORAGE)/model-store-tests"
	swiftc -O -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Contract.swift Shared/SpeechLink.swift Shared/ModelStore.swift Speech/Channel.swift Speech/Nemotron.swift Speech/QuietWindows.swift Vendor/Parakeet/*.swift Vendor/Nemotron/*.swift Shared/Feedback.swift $(CORRECTION) Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Tests/LifecycleTests.swift -o "$(STORAGE)/lifecycle-tests"
	"$(STORAGE)/lifecycle-tests"
	node Tests/capture.mjs
	python3 -B Tests/cleanup_test.py
	python3 -B Tests/duo_export_test.py
	python3 -B Tests/model_storage_test.py

.PHONY: check cleanup model package-models fixture
model:
	python3 Tools/model.py --fetch
	python3 Tools/model.py --nemotron --fetch
	python3 Tools/model.py --fluid --fetch
	python3 Tools/model.py --fluid-mini --fetch
package-models:
	python3 -B Tools/package-models.py
.PHONY: check-context
check-context:
	python3 -B Tests/context_probe.py Keyboard/English/context_model.bin
check: privacy-check check-context test input-test format-test mac-test
	python3 Tools/model.py
	python3 Tools/model.py --nemotron
	python3 Tools/model.py --fluid
	python3 Tools/model.py --fluid-mini
	plutil -lint */Info.plist App/PrivacyInfo.xcprivacy */Shared.entitlements Tools/Export.plist VoiceMill.xcodeproj/project.pbxproj
	$(MAKE) sim
	$(MAKE) mac-build
fixture:
	$(BUILD) -configuration Debug -destination '$(SIM_DEST)' SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG VOICE_MILL_FIXTURE $(EXTRA_TEST_FLAG)" build
.PHONY: cleanup-storage storage-check
cleanup-storage:
	python3 scripts/apple-storage.py clean

storage-check:
	python3 scripts/apple-storage.py check

model format-model mac-format-model package-models export duo-export: | storage-check

cleanup: cleanup-storage
	python3 Tools/cleanup.py --apply

.PHONY: format-test format-model mac-format-model mac-test mac-build mac-release mac-run mac-install mac-archive
MAC_SIGN = $(if $(wildcard .local/release.xcconfig),-xcconfig .local/release.xcconfig,CODE_SIGN_IDENTITY='-' CODE_SIGNING_REQUIRED=NO)
MAC_INSTALL_APP ?= /Applications/Voice Mill.app
format-model:
	bash Tools/format-model.sh
mac-format-model:
	bash Tools/format-model-mac.sh
mac-test: context-assets mac-audit-test
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex -D FORMAT_CONTEXT_ONLY Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Keyboard/EnglishContext.swift Shared/FormatTrial.swift $(SMART) Shared/Formatting/*.swift Mac/Hotkey/HotkeyStateMachine.swift Mac/Engine/IncrementalSegmenter.swift Mac/Storage/MacPreferences.swift Mac/Storage/TranscriptHistory.swift Tests/Mac/MacCoreTests.swift -o "$(STORAGE)/mac-tests"
	"$(STORAGE)/mac-tests"
mac-build:
	xcodebuild -quiet -project VoiceMill.xcodeproj -scheme VoiceMillMac -jobs 5 -derivedDataPath "$(DERIVED_DATA)" -configuration Debug -destination 'platform=macOS' CODE_SIGN_IDENTITY='-' CODE_SIGNING_REQUIRED=NO build
mac-release:
	xcodebuild -quiet -project VoiceMill.xcodeproj -scheme VoiceMillMac -jobs 5 -derivedDataPath "$(DERIVED_DATA)" -configuration Release -destination 'platform=macOS' $(MAC_SIGN) build
mac-run: mac-release
	open "$(DERIVED_DATA)/Build/Products/Release/VoiceMillMac.app"
mac-install: mac-release
	@pkill -x VoiceMillMac 2>/dev/null || true
	@sleep 0.5
	rm -rf "$(MAC_INSTALL_APP)"
	ditto "$(DERIVED_DATA)/Build/Products/Release/VoiceMillMac.app" "$(MAC_INSTALL_APP)"
	open "$(MAC_INSTALL_APP)"
mac-archive:
	xcodebuild -quiet -project VoiceMill.xcodeproj -scheme VoiceMillMac -jobs 5 -derivedDataPath "$(DERIVED_DATA)" $(RELEASE_XCCONFIG) -configuration Release -destination 'platform=macOS' -archivePath .build/VoiceMillMac.xcarchive archive
format-test:
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex -D FORMAT_CONTEXT_ONLY Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Keyboard/EnglishContext.swift Shared/FormatTrial.swift Tests/FormatTrialTests.swift -o "$(STORAGE)/format-tests"
	"$(STORAGE)/format-tests"

# Run against a booted simulator without requesting microphone access.
.PHONY: capture-press-test
capture-press-test:
	@test -n "$(UDID)" || { echo "Set UDID to a booted iOS Simulator"; exit 1; }
	xcrun --sdk iphonesimulator swiftc -target "$$(uname -m)-apple-ios26.0-simulator" -module-cache-path "$(STORAGE)/bridge-cache" Keyboard/KeyboardMicrophoneCapture.swift Keyboard/KeyboardMicrophoneCaptureSchemeHandler.swift Tests/CapturePressTests.swift -o "$(STORAGE)/press-tests"
	xcrun simctl spawn "$(UDID)" "$(STORAGE)/press-tests"

.PHONY: input-test
input-test:
	swiftc -module-cache-path "$(STORAGE)/mac-cache" Keyboard/TapOrder.swift Tests/TapTests.swift -o "$(STORAGE)/taps"
	"$(STORAGE)/taps"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/KeyGrid.swift Tests/KeyGridTests.swift Tests/PracticeTests.swift -o "$(STORAGE)/practice"
	"$(STORAGE)/practice"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" Shared/VoiceBuffer.swift Tests/VoiceTests.swift -o "$(STORAGE)/voice-tests"
	"$(STORAGE)/voice-tests"
	swiftc -O -whole-module-optimization -module-cache-path "$(STORAGE)/mac-cache" Vendor/Parakeet/*.swift Speech/QuietWindows.swift Tests/ModelInputTests.swift -o "$(STORAGE)/model-input"
	"$(STORAGE)/model-input"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/ModelStore.swift Shared/VoiceBuffer.swift Shared/LivePreview.swift Shared/Client.swift -D FORMAT_CONTEXT_ONLY Keyboard/EnglishContext.swift Shared/FormatTrial.swift App/EngineTrial.swift App/ComparisonReport.swift App/FormattingExperiment.swift Tests/RoutingTests.swift -o "$(STORAGE)/routing-tests"
	"$(STORAGE)/routing-tests"
	$(MAKE) shadow-test
	$(MAKE) spatial-test
	$(MAKE) autocorrect-audit-test
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Tests/WordTests.swift -o "$(STORAGE)/words"
	"$(STORAGE)/words"
	$(MAKE) context-slips

.PHONY: context-slips
context-slips: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Tests/ContextSlips.swift -o "$(STORAGE)/context-slips"
	"$(STORAGE)/context-slips"
	"$(STORAGE)/context-slips" --alternate

.PHONY: shadow-test spatial-test shadow-parity context-assets
context-assets:
	mkdir -p "$(STORAGE)/English"
	cp Keyboard/English/context_model.bin Keyboard/English/word_followers.txt Keyboard/English/strong_endings.txt Keyboard/English/frequent_pairs.txt Keyboard/English/phrase_starts.txt Keyboard/English/emoji_predictions.txt "$(STORAGE)/English/"

shadow-test: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/KeyGrid.swift Keyboard/ShadowDecoder.swift Tests/ShadowTests.swift -o "$(STORAGE)/shadow"
	"$(STORAGE)/shadow"

spatial-test: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Keyboard/TapOrder.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/ShadowDecoder.swift Keyboard/SpatialDecoder.swift Tests/SpatialTests.swift -o "$(STORAGE)/spatial"
	"$(STORAGE)/spatial"

shadow-parity: shadow-test decoder-lab-test
	cd "$(STORAGE)/decoder-33" && python3 -B "$(CURDIR)/Tests/DecoderLab/shadow_parity.py"

.PHONY: report-test telemetry-test autocorrect-audit-test mac-audit-test personal-replay
report-test:
	swiftc -D REPORT_TESTS -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Report.swift Shared/ReportStore.swift Tools/Review.swift Tests/ReportTests.swift -o "$(STORAGE)/report-tests"
	"$(STORAGE)/report-tests"

telemetry-test:
	swiftc -D REPORT_TESTS -D VOICE_MILL_PERSONAL -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Report.swift Shared/ReportStore.swift Shared/TypingTelemetry.swift Tools/Review.swift Tests/TelemetryTests.swift -o "$(STORAGE)/telemetry-tests-personal"
	"$(STORAGE)/telemetry-tests-personal"
	swiftc -D REPORT_TESTS -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Report.swift Shared/ReportStore.swift Shared/TypingTelemetry.swift Tools/Review.swift Tests/TelemetryTests.swift -o "$(STORAGE)/telemetry-tests-public"
	"$(STORAGE)/telemetry-tests-public"
	@! strings "$(STORAGE)/telemetry-tests-public" | grep -Eq 'PersonalTypingTraceStore|ExportVoiceMillTypingTraces|personal-typing-traces\.bin|\.vmtraces' || { echo "Personal trace markers leaked into public binary"; exit 1; }

autocorrect-audit-test: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Keyboard/TapOrder.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/KeyGrid.swift Keyboard/ShadowDecoder.swift Keyboard/SpatialDecoder.swift Tests/AutocorrectAuditTests.swift -o "$(STORAGE)/autocorrect-audit-tests"
	"$(STORAGE)/autocorrect-audit-tests"

mac-audit-test:
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift Mac/Insertion/DictationObservation.swift Tests/Mac/ObservationTests.swift -o "$(STORAGE)/observation-tests"
	"$(STORAGE)/observation-tests"
	swiftc -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/ModelStore.swift Shared/ModelDownloaderCore.swift Mac/Hotkey/HotkeyStateMachine.swift Mac/Audio/AudioDeviceManager.swift Mac/Audio/MacAudioCapture.swift Tests/MacAuditTests.swift -o "$(STORAGE)/mac-audit-tests"
	"$(STORAGE)/mac-audit-tests"

TRACES ?= .local/typing-corpus/traces.jsonl
REPLAY_ARGS ?=
personal-replay: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Shared/Report.swift Shared/TypingTelemetry.swift Keyboard/Conventions.swift Keyboard/TapOrder.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/ShadowDecoder.swift Keyboard/SpatialDecoder.swift Tests/PersonalReplay.swift -o "$(STORAGE)/personal-replay"
	"$(STORAGE)/personal-replay" "$(TRACES)" $(REPLAY_ARGS)

.PHONY: touch-replay
touch-replay:
	mkdir -p "$(STORAGE)/English"
	cp Keyboard/English/context_model.bin Keyboard/English/word_followers.txt Keyboard/English/strong_endings.txt Keyboard/English/frequent_pairs.txt Keyboard/English/phrase_starts.txt Keyboard/English/emoji_predictions.txt "$(STORAGE)/English/"
	python3 Tests/touch_replay.py "$(TSI)" "$(STORAGE)/tsi.json"
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path "$(STORAGE)/mac-cache" -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Tests/TouchReplay.swift -o "$(STORAGE)/touch"
	"$(STORAGE)/touch" "$(STORAGE)/tsi.json" "$(STORAGE)/tsi-corrected.json"
	"$(STORAGE)/touch" "$(STORAGE)/tsi-held.json"
	"$(STORAGE)/touch" "$(STORAGE)/tsi-pooled.json"
	"$(STORAGE)/touch" "$(STORAGE)/tsi-spatial.json"

.PHONY: context-replay
context-replay: touch-replay
	# The checksum-pinned probe runs .build/touch relative to its working directory.
	mkdir -p "$(STORAGE)/.build" "$(STORAGE)/Keyboard"
	cp -R "$(STORAGE)/touch" "$(STORAGE)/English" "$(STORAGE)/.build/"
	cp -R Keyboard/English "$(STORAGE)/Keyboard/"
	context="$$(realpath "$(CONTEXT)")" && mail="$$(realpath "$(MAIL)")" && \
	  cd "$(STORAGE)" && python3 "$(CURDIR)/Tests/context_probe.py" "$$context" tsi-corrected.json "$$mail"

.PHONY: decoder-lab-fetch decoder-lab-test decoder-lab decoder-lab-verify
EXTRAS ?= 0
decoder-lab-fetch:
	bash Tests/DecoderLab/fetch.sh "$(EXTRAS)"

decoder-lab-test:
	bash Tests/DecoderLab/reference.sh
	cd "$(STORAGE)/decoder-33" && python3 -B "$(CURDIR)/Tests/DecoderLab/test_lab.py"

decoder-lab: decoder-lab-test
	bash Tests/DecoderLab/run.sh "$(EXTRAS)"

decoder-lab-verify:
	cd "$(STORAGE)/decoder-33" && python3 -B "$(CURDIR)/Tests/DecoderLab/summary.py" --verify "$(EXTRAS)"

.PHONY: format-lab-test format-lab-fetch format-lab format-lab-verify
FORMAT_MODEL ?= $(shell dirname "$$(git rev-parse --path-format=absolute --git-common-dir)")/.build/models/parakeet
FORMAT_PY = "$(STORAGE)/format-37/env/bin/python" -B
APPLE ?= 0

format-lab-test:
	bash Tests/FormatLab/build.sh
	python3 -B Tests/FormatLab/test_lab.py
	python3 -B Tests/FormatLab/evaluate.py
	python3 -B Tests/FormatLab/verify.py "$(STORAGE)/format-37/local/scores.csv"

format-lab-fetch:
	bash Tests/FormatLab/fetch.sh

format-lab:
	test -x "$(STORAGE)/format-37/env/bin/python"
	bash Tests/FormatLab/build.sh all "$(APPLE)"
	$(FORMAT_PY) Tests/FormatLab/replay.py "$(FORMAT_MODEL)"
	$(FORMAT_PY) Tests/FormatLab/replay.py "$(FORMAT_MODEL)" --long
	$(FORMAT_PY) Tests/FormatLab/test_lab.py
ifeq ($(APPLE),1)
	$(FORMAT_PY) Tests/FormatLab/apple.py
	$(FORMAT_PY) Tests/FormatLab/apple.py --index
endif
	HF_HUB_OFFLINE=1 TOKENIZERS_PARALLELISM=false $(FORMAT_PY) Tests/FormatLab/evaluate.py --all --audio $(if $(filter 1,$(APPLE)),--apple)
	$(FORMAT_PY) Tests/FormatLab/verify.py "$(STORAGE)/format-37/full/scores.csv" --full $(if $(filter 1,$(APPLE)),--apple)

format-lab-verify:
	python3 -B Tests/FormatLab/verify.py Tests/FormatLab/results.csv --full --apple
