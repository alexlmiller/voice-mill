# Voice Mill

US English iPhone keyboard (iOS 26+) with touch-aware spatial autocorrect, swipe typing, and offline on-device dictation (Parakeet and streaming Nemotron).

- **TestFlight:** Join the [public beta](https://testflight.apple.com/join/tsF3b3DD).
- **Offline & private:** All typing, calibration, and speech recognition run on device. See [PRIVACY.md](PRIVACY.md).
- **Requirements:** iOS 26+, ~870 MB install size (bundled speech models), and **Allow Full Access** (for the local audio extension and shared app/keyboard Keychain).

## Setup

1. Open Voice Mill and tap **Allow microphone**.
2. Go to **Settings → General → Keyboard → Keyboards → Add New Keyboard → Voice Mill**, then enable **Allow Full Access**.
3. Switch to Voice Mill with the globe key. Tap the mic to start and stop, or hold to talk and release to insert.

Use **Personalization → Typing calibration** to adapt autocorrect to each screen and orientation on your iPhone, and **Dictionary** for custom replacements and learned words. Speech model selection, diagnostics, engine comparisons, and opt-in local telemetry live under **Advanced**.

## Build

Requires Xcode 27.3+, Python 3.10+, and Node.

```sh
make model format-model   # Fetch and verify speech and formatting models
make check                # Run privacy check, unit tests, and simulator build
```

For signed device or TestFlight builds, put local signing overrides in gitignored `.local/release.xcconfig` (`VOICEMILL_BASE_ID`, `DEVELOPMENT_TEAM`, and optional `VOICEMILL_PROFILE_{APP,KEYBOARD,SPEECH}`). Never commit signing files, keys, or personal data (`make privacy-check` enforces this).

Run `make cleanup` to reclaim disposable `.build/` caches.

## Docs & Licenses

Voice Mill is [MIT licensed](LICENSE). Third-party code, wordlists, and model notices live in [App/Notices.txt](App/Notices.txt).

[Privacy Policy](PRIVACY.md) · [Decoder benchmarks](Tests/DecoderLab/README.md) · [Formatting benchmarks](Tests/FormatLab/README.md) · [Parakeet](Tools/model.json) · [Nemotron](Tools/nemotron.json)
