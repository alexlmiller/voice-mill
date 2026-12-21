# Voice Mill

US English keyboard with swipe typing and on-device dictation for iPhone (iOS 18+).

For streaming, choose **Dictate → Live preview → Nemotron**. The keyboard loads the model when it appears. Nemotron 3.5 ASR Streaming 0.6B processes 160 ms chunks using cached encoder state and flushes the remaining audio on stop. The keyboard falls back to Parakeet TDT v3 if streaming fails or returns no text. Off keeps Parakeet without drafts. Parakeet preview uses snapshots. Apple speech backup and Apple live preview require an iOS 26 SDK build running on iOS 26 or later.

## Set up the keyboard

1. Open Voice Mill and tap **Allow microphone**.
2. Go to **Settings → General → Keyboard → Keyboards → Add New Keyboard**. Choose **Voice Mill**, open its entry and enable **Allow Full Access**.
3. In **Dictate → Try the keyboard**, select Voice Mill. Tap the teal mic to start and again to insert. Tap **×** to discard.

Turn on **Dictate → Lowercase dictation** to lowercase live drafts and final transcripts, including phrase replacements. Manual typing is unchanged.

Hold the mic to wait longer than three seconds before speaking. Release to insert. If recognition fails, use **Retry recording** within two minutes in the same field.

Say “new line” for a line break or “period, new paragraph, new paragraph” for a blank line.

Audio stays in memory on the phone. **Live preview** defaults to off. If enabled, the receiving app can retain drafts even after cancellation.

## Calibrate and share results

Complete ten phrases in **Test → Type** using one display and orientation. Enable **Use my key patterns** when repeated slips qualify. Each iPhone learns layouts separately. **Clear calibration** removes practice history and disables those patterns.

| Export | Contents |
| --- | --- |
| **Feedback → Share counts & times** | Counts, ratings, engine status and timings. Excludes text and learned words. |
| **Test → Share 10 results** | One Type or Speak run, including prompts, final text and available taps or transcripts. |
| **Test → Share calibration summary** | Up to 32 results across both modes, including practice text. |

## Build

Tested with Xcode 27.3, Python 3.10+ and Node.

```sh
make model   # Fetch and verify both local speech models
make check   # Run tests and build for the simulator
```

For a device build from the shared repo, set your `base` bundle ID and `team` in [Tools/project.py](Tools/project.py). Run `python3 Tools/project.py` and open `VoiceMill.xcodeproj`. The app and keyboard share a Keychain group. The keyboard profile needs `inter-app-audio`.

Preview cleanup with `python3 Tools/cleanup.py`. Run `make cleanup` when builds are idle.

[Decoder benchmarks](Tests/DecoderLab/README.md) · [Model checksums](Tools/model.json) · [Third-party notices](App/Notices.txt)

## Contribute

Use a branch. Direct pushes to shared `main` pause automatic updates. Keep signing settings, report keys and personal test data out of commits. Retain the notices with the code and data. Their licenses cover only the credited components.

## Nemotron tests

After fetching the models, run the following on Apple silicon with macOS 15 or later. Supply a 16 kHz mono speech recording. The test checks that drafts arrive before the final flush and that the final text matches a single submission.

```sh
swiftc -O Vendor/Nemotron/*.swift Speech/Nemotron.swift Tests/NemotronSmoke.swift -o .build/nemo
.build/nemo speech.wav
```

For the simulator, put the same clip in the debug app’s Documents folder as `live.wav` and launch with `--live-probe --nemotron`. The two runs write drafts and final timing to `Documents/live.txt`. Use synthetic speech because this debug probe logs text. Core ML allows CPU and Neural Engine execution. Device placement and memory use require profiling on a physical iPhone.

The [Core ML model](https://huggingface.co/mattt/nemotron-3.5-asr-streaming-0.6b-coreml) is pinned in Tools/nemotron.json. The runtime adapts the [AnySpeechRecognizer prototype](https://github.com/mattt/AnySpeechRecognizer/tree/5d78eda442e050af0d6cd7b1fee09f81964e85ad) under Apache 2.0.
