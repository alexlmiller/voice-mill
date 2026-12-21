UDID ?=
SIM_DEST = $(if $(UDID),platform=iOS Simulator$(comma)id=$(UDID),generic/platform=iOS Simulator)
comma := ,
BUILD = xcodebuild -quiet -project VoiceMill.xcodeproj -scheme VoiceMill -jobs 5 -derivedDataPath .build/dd
.PHONY: sim archive export test
sim:
	$(BUILD) -configuration Debug -destination '$(SIM_DEST)' build
archive: check-context
	@! grep -Eq 'audio-test\.wav|apple-trace\.txt' VoiceMill.xcodeproj/project.pbxproj || { echo "Regenerate the project without the audio fixture"; exit 1; }
	$(BUILD) -configuration Release -destination 'generic/platform=iOS' -archivePath .build/VoiceMill.xcarchive archive
export:
	xcodebuild -exportArchive -archivePath .build/VoiceMill.xcarchive -exportPath .build/export -exportOptionsPlist Tools/Export.plist
test: report-test
	mkdir -p .build
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Shared/Personal.swift Shared/Stats.swift Tests/main.swift -o .build/check
	.build/check
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Keyboard/Conventions.swift Tests/ConventionTests.swift -o .build/conventions
	.build/conventions
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Keyboard/InlineDraft.swift Tests/DraftTests.swift -o .build/drafts
	.build/drafts
	node Tests/capture.mjs
	python3 -B Tests/cleanup_test.py

.PHONY: check cleanup model fixture
model:
	python3 Tools/model.py --fetch
	python3 Tools/model.py --nemotron --fetch
.PHONY: check-context
check-context:
	python3 -B Tests/context_probe.py Keyboard/English/context_model.bin
check: check-context test input-test
	python3 Tools/model.py
	python3 Tools/model.py --nemotron
	plutil -lint */Info.plist App/PrivacyInfo.xcprivacy */Shared.entitlements Tools/Export.plist VoiceMill.xcodeproj/project.pbxproj
	$(MAKE) sim
fixture:
	$(BUILD) -configuration Debug -destination '$(SIM_DEST)' SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG VOICE_MILL_FIXTURE $(EXTRA_TEST_FLAG)" build
cleanup:
	python3 Tools/cleanup.py --apply

.PHONY: input-test
input-test:
	mkdir -p .build
	swiftc -module-cache-path .build/mac-cache Keyboard/TapOrder.swift Tests/TapTests.swift -o .build/taps
	.build/taps
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Shared/Stats.swift Shared/Calibration.swift Keyboard/KeyGrid.swift Tests/KeyGridTests.swift Tests/PracticeTests.swift -o .build/practice
	.build/practice
	swiftc -module-cache-path .build/mac-cache Shared/VoiceBuffer.swift Tests/VoiceTests.swift -o .build/voice-tests
	.build/voice-tests
	swiftc -O -whole-module-optimization -module-cache-path .build/mac-cache Vendor/Parakeet/*.swift Tests/ModelInputTests.swift -o .build/model-input
	.build/model-input
	swiftc -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Shared/Stats.swift Shared/VoiceBuffer.swift Shared/LivePreview.swift Shared/Client.swift Tests/RoutingTests.swift -o .build/routing-tests
	.build/routing-tests
	$(MAKE) shadow-test
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Tests/WordTests.swift -o .build/words
	.build/words

.PHONY: shadow-test shadow-parity
shadow-test:
	mkdir -p .build/English
	cp Keyboard/English/context_model.bin Keyboard/English/word_followers.txt Keyboard/English/strong_endings.txt Keyboard/English/frequent_pairs.txt Keyboard/English/phrase_starts.txt Keyboard/English/emoji_predictions.txt .build/English/
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Keyboard/KeyGrid.swift Keyboard/ShadowDecoder.swift Tests/ShadowTests.swift -o .build/shadow
	.build/shadow

shadow-parity: shadow-test decoder-lab-test
	cd .build/decoder-33 && python3 -B ../../Tests/DecoderLab/shadow_parity.py

.PHONY: report-test
report-test:
	mkdir -p .build
	swiftc -D REPORT_TESTS -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Shared/Stats.swift Shared/Report.swift Shared/ReportStore.swift Tools/Review.swift Tests/ReportTests.swift -o .build/report-tests
	.build/report-tests

.PHONY: touch-replay
touch-replay:
	mkdir -p .build/English
	cp Keyboard/English/context_model.bin Keyboard/English/word_followers.txt Keyboard/English/strong_endings.txt Keyboard/English/frequent_pairs.txt Keyboard/English/phrase_starts.txt Keyboard/English/emoji_predictions.txt .build/English/
	python3 Tests/touch_replay.py "$(TSI)" .build/tsi.json
	swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path .build/mac-cache -enable-bare-slash-regex Shared/Feedback.swift Shared/Correction.swift Shared/Stats.swift Shared/Calibration.swift Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/EnglishData.swift Keyboard/EnglishContext.swift Keyboard/SpellingSearch.swift Keyboard/Words.swift Tests/TouchReplay.swift -o .build/touch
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
