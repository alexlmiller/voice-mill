-include .local/local.mk
UDID ?=
SIM_DEST = $(if $(UDID),platform=iOS Simulator$(comma)id=$(UDID),generic/platform=iOS Simulator)
comma := ,
CORRECTION = Shared/Correction.swift Shared/SpokenNumbers.swift
RELEASE_XCCONFIG = $(if $(wildcard .local/release.xcconfig),-xcconfig .local/release.xcconfig,)
EXPORT_PLIST ?= $(if $(wildcard .local/Export-TestFlight.plist),.local/Export-TestFlight.plist,Tools/Export.plist)
DUO_EXPORT_PLIST ?= .local/Export-Duo.plist
DERIVED_DATA ?= $(if $(and $(DEV_BUILD_ROOT),$(wildcard $(DEV_BUILD_ROOT)/.)),$(DEV_BUILD_ROOT)/voice-mill/dd,.build/dd)
BUILD = xcodebuild -quiet -project VoiceMill.xcodeproj -scheme VoiceMill -jobs 5 -derivedDataPath "$(DERIVED_DATA)"
.PHONY: sim archive personal-archive export duo-export testflight-export test privacy-check
sim:
	$(BUILD) -configuration Debug -destination '$(SIM_DEST)' build
archive: check-context
	@! grep -Eq 'audio-test\.wav|apple-trace\.txt' VoiceMill.xcodeproj/project.pbxproj || { echo "Regenerate the project without the audio fixture"; exit 1; }
	$(BUILD) $(RELEASE_XCCONFIG) -configuration Release -destination 'generic/platform=iOS' -archivePath .build/VoiceMill.xcarchive archive
personal-archive: check-context
	@test -f .local/personal.xcconfig || { echo "Create .local/personal.xcconfig first (see README.md)"; exit 1; }
	@! grep -Eq 'audio-test\.wav|apple-trace\.txt' VoiceMill.xcodeproj/project.pbxproj || { echo "Regenerate the project without the audio fixture"; exit 1; }
	$(BUILD) -xcconfig .local/personal.xcconfig -configuration Release -destination 'generic/platform=iOS' -archivePath .build/VoiceMill.xcarchive archive
export:
	xcodebuild -exportArchive -archivePath .build/VoiceMill.xcarchive -exportPath .build/export -exportOptionsPlist $(EXPORT_PLIST)
duo-export:
	@test -f "$(DUO_EXPORT_PLIST)" || { echo "Missing $(DUO_EXPORT_PLIST)"; exit 1; }
	xcodebuild -exportArchive -archivePath .build/VoiceMill.xcarchive -exportPath .build/duo-export -exportOptionsPlist "$(DUO_EXPORT_PLIST)"
testflight-export:
	python3 -B Tools/testflight.py
privacy-check:
	python3 -B Tools/check-privacy.py
test: report-test telemetry-test
	mkdir -p .build
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Tests/main.swift -o .build/check
	.build/check
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Keyboard/Conventions.swift Tests/ConventionTests.swift -o .build/conventions
	.build/conventions
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Keyboard/InlineDraft.swift Tests/DraftTests.swift -o .build/drafts
	.build/drafts
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/ModelStore.swift App/ModelInstaller.swift Tests/ModelStoreTests.swift -o .build/model-store-tests
	.build/model-store-tests
	swiftc -O -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Contract.swift Shared/SpeechLink.swift Shared/ModelStore.swift Speech/Channel.swift Speech/Nemotron.swift Speech/QuietWindows.swift Vendor/Parakeet/*.swift Vendor/Nemotron/*.swift Shared/Feedback.swift $(CORRECTION) Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Tests/LifecycleTests.swift -o .build/lifecycle-tests
	.build/lifecycle-tests
	node Tests/capture.mjs
	python3 -B Tests/cleanup_test.py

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
cleanup:
	python3 Tools/cleanup.py --apply

.PHONY: format-test format-model mac-format-model mac-test mac-build mac-release mac-run mac-install mac-archive
MAC_SIGN = $(if $(wildcard .local/release.xcconfig),-xcconfig .local/release.xcconfig,CODE_SIGN_IDENTITY='-' CODE_SIGNING_REQUIRED=NO)
MAC_INSTALL_APP ?= /Applications/Voice Mill.app
format-model:
	bash Tools/format-model.sh
mac-format-model:
	bash Tools/format-model-mac.sh
mac-test: context-assets mac-audit-test
	mkdir -p .build
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex -D FORMAT_CONTEXT_ONLY Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Keyboard/EnglishContext.swift Shared/FormatTrial.swift Shared/Formatting/*.swift Mac/Hotkey/HotkeyStateMachine.swift Mac/Engine/IncrementalSegmenter.swift Mac/Storage/MacPreferences.swift Mac/Storage/TranscriptHistory.swift Tests/Mac/MacCoreTests.swift -o .build/mac-tests
	.build/mac-tests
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
	mkdir -p .build
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex -D FORMAT_CONTEXT_ONLY Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Keyboard/EnglishContext.swift Shared/FormatTrial.swift Tests/FormatTrialTests.swift -o .build/format-tests
	.build/format-tests

.PHONY: input-test
input-test:
	mkdir -p .build
	swiftc -module-cache-path .build/mac-cache Keyboard/TapOrder.swift Tests/TapTests.swift -o .build/taps
	.build/taps
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/KeyGrid.swift Tests/KeyGridTests.swift Tests/PracticeTests.swift -o .build/practice
	.build/practice
	swiftc -module-cache-path .build/mac-cache Shared/VoiceBuffer.swift Tests/VoiceTests.swift -o .build/voice-tests
	.build/voice-tests
	swiftc -O -whole-module-optimization -module-cache-path .build/mac-cache Vendor/Parakeet/*.swift Speech/QuietWindows.swift Tests/ModelInputTests.swift -o .build/model-input
	.build/model-input
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/ModelStore.swift Shared/VoiceBuffer.swift Shared/LivePreview.swift Shared/Client.swift -D FORMAT_CONTEXT_ONLY Keyboard/EnglishContext.swift Shared/FormatTrial.swift App/EngineTrial.swift App/ComparisonReport.swift App/FormattingExperiment.swift Tests/RoutingTests.swift -o .build/routing-tests
	.build/routing-tests
	$(MAKE) shadow-test
	$(MAKE) spatial-test
	$(MAKE) autocorrect-audit-test
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Tests/WordTests.swift -o .build/words
	.build/words
	$(MAKE) context-slips

.PHONY: context-slips
context-slips: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Tests/ContextSlips.swift -o .build/context-slips
	.build/context-slips
	.build/context-slips --alternate

.PHONY: shadow-test spatial-test shadow-parity context-assets
context-assets:
	mkdir -p .build/English
	cp Keyboard/English/context_model.bin Keyboard/English/word_followers.txt Keyboard/English/strong_endings.txt Keyboard/English/frequent_pairs.txt Keyboard/English/phrase_starts.txt Keyboard/English/emoji_predictions.txt .build/English/

shadow-test: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/KeyGrid.swift Keyboard/ShadowDecoder.swift Tests/ShadowTests.swift -o .build/shadow
	.build/shadow

spatial-test: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Keyboard/TapOrder.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/ShadowDecoder.swift Keyboard/SpatialDecoder.swift Tests/SpatialTests.swift -o .build/spatial
	.build/spatial

shadow-parity: shadow-test decoder-lab-test
	cd .build/decoder-33 && python3 -B ../../Tests/DecoderLab/shadow_parity.py

.PHONY: report-test telemetry-test autocorrect-audit-test mac-audit-test personal-replay
report-test:
	mkdir -p .build
	swiftc -D REPORT_TESTS -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Report.swift Shared/ReportStore.swift Tools/Review.swift Tests/ReportTests.swift -o .build/report-tests
	.build/report-tests

telemetry-test:
	mkdir -p .build
	swiftc -D REPORT_TESTS -D VOICE_MILL_PERSONAL -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Report.swift Shared/ReportStore.swift Shared/TypingTelemetry.swift Tools/Review.swift Tests/TelemetryTests.swift -o .build/telemetry-tests-personal
	.build/telemetry-tests-personal
	swiftc -D REPORT_TESTS -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Report.swift Shared/ReportStore.swift Shared/TypingTelemetry.swift Tools/Review.swift Tests/TelemetryTests.swift -o .build/telemetry-tests-public
	.build/telemetry-tests-public
	@! strings .build/telemetry-tests-public | grep -Eq 'PersonalTypingTraceStore|ExportVoiceMillTypingTraces|personal-typing-traces\.bin|\.vmtraces' || { echo "Personal trace markers leaked into public binary"; exit 1; }

autocorrect-audit-test: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Personal.swift Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Keyboard/TapOrder.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/KeyGrid.swift Keyboard/ShadowDecoder.swift Keyboard/SpatialDecoder.swift Tests/AutocorrectAuditTests.swift -o .build/autocorrect-audit-tests
	.build/autocorrect-audit-tests

mac-audit-test:
	mkdir -p .build
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/ModelStore.swift Shared/ModelDownloaderCore.swift Mac/Hotkey/HotkeyStateMachine.swift Mac/Audio/AudioDeviceManager.swift Mac/Audio/MacAudioCapture.swift Tests/MacAuditTests.swift -o .build/mac-audit-tests
	.build/mac-audit-tests

TRACES ?= .local/typing-corpus/traces.jsonl
REPLAY_ARGS ?=
personal-replay: context-assets
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Shared/Report.swift Shared/TypingTelemetry.swift Keyboard/Conventions.swift Keyboard/TapOrder.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/ShadowDecoder.swift Keyboard/SpatialDecoder.swift Tests/PersonalReplay.swift -o .build/personal-replay
	.build/personal-replay "$(TRACES)" $(REPLAY_ARGS)

.PHONY: touch-replay
touch-replay:
	mkdir -p .build/English
	cp Keyboard/English/context_model.bin Keyboard/English/word_followers.txt Keyboard/English/strong_endings.txt Keyboard/English/frequent_pairs.txt Keyboard/English/phrase_starts.txt Keyboard/English/emoji_predictions.txt .build/English/
	python3 Tests/touch_replay.py "$(TSI)" .build/tsi.json
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift $(CORRECTION) Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Tests/TouchReplay.swift -o .build/touch
	.build/touch .build/tsi.json .build/tsi-corrected.json
	.build/touch .build/tsi-held.json
	.build/touch .build/tsi-pooled.json
	.build/touch .build/tsi-spatial.json

.PHONY: context-replay
context-replay: touch-replay
	python3 Tests/context_probe.py "$(CONTEXT)" .build/tsi-corrected.json "$(MAIL)"

.PHONY: decoder-lab-fetch decoder-lab-test decoder-lab decoder-lab-verify
EXTRAS ?= 0
decoder-lab-fetch:
	bash Tests/DecoderLab/fetch.sh "$(EXTRAS)"

decoder-lab-test:
	bash Tests/DecoderLab/reference.sh
	cd .build/decoder-33 && python3 -B ../../Tests/DecoderLab/test_lab.py

decoder-lab: decoder-lab-test
	bash Tests/DecoderLab/run.sh "$(EXTRAS)"

decoder-lab-verify:
	cd .build/decoder-33 && python3 -B ../../Tests/DecoderLab/summary.py --verify "$(EXTRAS)"

.PHONY: format-lab-test format-lab-fetch format-lab format-lab-verify
FORMAT_MODEL ?= $(shell dirname "$$(git rev-parse --path-format=absolute --git-common-dir)")/.build/models/parakeet
FORMAT_PY = .build/format-37/env/bin/python -B
APPLE ?= 0

format-lab-test:
	bash Tests/FormatLab/build.sh
	python3 -B Tests/FormatLab/test_lab.py
	python3 -B Tests/FormatLab/evaluate.py
	python3 -B Tests/FormatLab/verify.py .build/format-37/local/scores.csv

format-lab-fetch:
	bash Tests/FormatLab/fetch.sh

format-lab:
	test -x .build/format-37/env/bin/python
	bash Tests/FormatLab/build.sh all "$(APPLE)"
	$(FORMAT_PY) Tests/FormatLab/replay.py "$(FORMAT_MODEL)"
	$(FORMAT_PY) Tests/FormatLab/replay.py "$(FORMAT_MODEL)" --long
	$(FORMAT_PY) Tests/FormatLab/test_lab.py
ifeq ($(APPLE),1)
	$(FORMAT_PY) Tests/FormatLab/apple.py
	$(FORMAT_PY) Tests/FormatLab/apple.py --index
endif
	HF_HUB_OFFLINE=1 TOKENIZERS_PARALLELISM=false $(FORMAT_PY) Tests/FormatLab/evaluate.py --all --audio $(if $(filter 1,$(APPLE)),--apple)
	$(FORMAT_PY) Tests/FormatLab/verify.py .build/format-37/full/scores.csv --full $(if $(filter 1,$(APPLE)),--apple)

format-lab-verify:
	python3 -B Tests/FormatLab/verify.py Tests/FormatLab/results.csv --full --apple
