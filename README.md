# Voice Mill

US English iPhone keyboard (iOS 26+) with touch-aware spatial autocorrect, swipe typing, and offline on-device dictation (Parakeet and streaming Nemotron).

- **TestFlight:** Join the [public beta](https://testflight.apple.com/join/tsF3b3DD).
- **Offline & private:** All typing, calibration, and speech recognition run on device. Speech models download once over HTTPS from GitHub Releases (SHA-256 verified) into the shared App Group container so app updates stay small (~28 MB). See [PRIVACY.md](PRIVACY.md).
- **Requirements:** iOS 26+, ~28 MB app download (+242 MB one-time Parakeet download; optional 553 MB Nemotron download in **Advanced**), and **Allow Full Access** (for the local audio extension, shared App Group models, and Keychain settings).

## Setup

1. Open Voice Mill — it downloads the Parakeet speech model automatically — and tap **Allow microphone**.
2. Go to **Settings → General → Keyboard → Keyboards → Add New Keyboard → Voice Mill**, then enable **Allow Full Access**.
3. Switch to Voice Mill with the globe key. Tap the mic to start and stop, or hold to talk and release to insert.

Use **Personalization → Typing calibration** to adapt autocorrect to each screen and orientation on your iPhone, and **Dictionary** for custom replacements and learned words. Speech model downloads/selection, diagnostics, engine comparisons, and opt-in local telemetry live under **Advanced**.

## Build

Requires Xcode 27.3+, Python 3.10+, and Node.

```sh
make format-model          # Fetch and verify formatting lab model
make check                 # Run privacy check, unit tests, and simulator build
make model package-models  # Optional: fetch & package speech model .aar release archives
```

For signed device or TestFlight builds, put local signing overrides in gitignored `.local/release.xcconfig` (`VOICEMILL_BASE_ID`, `DEVELOPMENT_TEAM`, `VOICEMILL_MODEL_BASE_URL` using `https:/$()/...` so `//` isn't treated as a comment, and optional `VOICEMILL_PROFILE_{APP,KEYBOARD,SPEECH}`). Never commit signing files, keys, or personal data (`make privacy-check` enforces this).

Run `make cleanup` to reclaim disposable `.build/` caches.

## Docs & Licenses

Voice Mill is [MIT licensed](LICENSE). Third-party code, wordlists, and model notices live in [App/Notices.txt](App/Notices.txt).

[Privacy Policy](PRIVACY.md) · [Decoder benchmarks](Tests/DecoderLab/README.md) · [Formatting benchmarks](Tests/FormatLab/README.md) · [Parakeet](Tools/model.json) · [Nemotron](Tools/nemotron.json)
