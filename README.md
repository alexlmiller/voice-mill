# Voice Mill

US English keyboard with swipe typing and on-device dictation for iPhone (iOS 26+).

## Set up the keyboard

1. Open Voice Mill and tap **Allow microphone**.
2. Go to **Settings → General → Keyboard → Keyboards → Add New Keyboard**. Choose **Voice Mill**, open its entry and enable **Allow Full Access**.
3. In **Dictate → Try the keyboard**, select Voice Mill. Tap the teal mic to start and again to insert. Tap **×** to discard.

Hold the mic to wait longer than three seconds before speaking. Release to insert. If recognition fails, use **Retry recording** within two minutes in the same field.

Choose **Dictate → Dictation engine**. Nemotron streams as you speak and falls back to Parakeet if the stream fails. Dictation converts spoken decimals and percentages to digits when you stop.

Say “new line” for a line break or “period, new paragraph, new paragraph” for a blank line.

Audio stays in memory on the phone. **Live preview** defaults to off. If enabled, the receiving app can retain drafts even after cancellation.

## Calibrate and share results

Complete ten phrases in **Test → Type** using one display and orientation. Enable **Use my key patterns** when repeated slips qualify. Each iPhone learns layouts separately. **Clear calibration** removes practice history and disables those patterns.

In **Dictate → Compare engines**, record once and tap **Stop and compare** to compare cleanup, Edge, Apple, Edge followed by Apple and a rewrite on the same audio.

| Export | Contents |
| --- | --- |
| **Compare engines → Share results** | Both transcripts, timings, formatting suggestions and rejection reasons. Excludes audio. |
| **Feedback → Share counts & times** | Counts, ratings, engine status and timings. Excludes text and learned words. |
| **Test → Share 10 results** | One Type or Speak run, including prompts, final text and available taps or transcripts. |
| **Test → Share calibration summary** | Up to 32 results across both modes, including practice text. |

## Build

Tested with Xcode 27.3, Python 3.10+ and Node.

```sh
make model format-model   # Fetch and verify speech and formatting models
make check   # Run tests and build for the simulator
```

For a device build from the shared repo, set your `base` bundle ID and `team` in [Tools/project.py](Tools/project.py). Run `python3 Tools/project.py` and open `VoiceMill.xcodeproj`. The app and keyboard share a Keychain group. The keyboard profile needs `inter-app-audio`.

Preview cleanup with `python3 Tools/cleanup.py`. Run `make cleanup` when builds are idle.

[Decoder benchmarks](Tests/DecoderLab/README.md) · [Formatting benchmarks](Tests/FormatLab/README.md) · [Parakeet](Tools/model.json) · [Nemotron](Tools/nemotron.json) · [Third-party notices](App/Notices.txt)

## Contribute

Use a branch. Direct pushes to shared `main` pause automatic updates. Keep signing settings, report keys and personal test data out of commits. Retain the notices with the code and data. Their licenses cover only the credited components.
