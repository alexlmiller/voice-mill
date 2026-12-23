# Voice Mill

US English iPhone keyboard (iOS 26+) and native macOS voice-writing app (macOS 26+) powered by offline on-device speech recognition (Parakeet and streaming Nemotron) and on-device formatting.

- **TestFlight (iOS):** Join the [public beta](https://testflight.apple.com/join/tsF3b3DD).
- **Offline & private:** All typing, calibration, speech recognition, and formatting run on device. See [PRIVACY.md](PRIVACY.md).
- **Requirements:** iOS 26+ (iPhone keyboard, ~870 MB install, **Allow Full Access**) or macOS 26+ (Mac app, **Microphone** + **Accessibility**).

## Setup (iOS)

1. Open Voice Mill and tap **Allow microphone**.
2. Go to **Settings → General → Keyboard → Keyboards → Add New Keyboard → Voice Mill**, then enable **Allow Full Access**.
3. Switch to Voice Mill with the globe key. Tap the mic to start and stop, or hold to talk and release to insert.

Use **Personalization → Typing calibration** to adapt autocorrect to each screen and orientation on your iPhone, and **Dictionary** for custom replacements and learned words. Speech model selection, diagnostics, engine comparisons, and opt-in local telemetry live under **Advanced**.

## Setup (macOS)

1. Run `make model mac-format-model` and `make mac-install` (installs to `/Applications/Voice Mill.app`, signed with `.local/release.xcconfig` when present).
2. Complete onboarding to grant **Microphone** and **Accessibility** permissions.
3. Hold `Right ⌥` (customizable to `Fn / 🌐`, chords, or combos in **Settings**) to speak and release to insert, or double-tap for hands-free continuous dictation (tap again to finish, `Esc` to cancel, `⌃⌘V` to paste last).

Configure per-app formatting **Styles**, **Dictionary**, **Snippets**, and local **History / Privacy Mode** from the menu bar icon or main window.

## Build

Requires Xcode 27.3+, Python 3.10+, and Node.

```sh
make model format-model   # Fetch and verify iOS speech and formatting models
make mac-format-model     # Fetch and verify macOS static Edge-Punct-Casing runtimes
make check                # Run privacy check, unit tests (iOS + Mac), and iOS simulator build
make mac-test mac-build   # Run Mac core unit tests and build VoiceMillMac.app
```

For signed device or TestFlight builds, put local signing overrides in gitignored `.local/release.xcconfig` (`VOICEMILL_BASE_ID`, `DEVELOPMENT_TEAM`, and optional `VOICEMILL_PROFILE_{APP,KEYBOARD,SPEECH}`). Never commit signing files, keys, or personal data (`make privacy-check` enforces this).

Run `make cleanup` to reclaim disposable `.build/` caches.

## Docs & Licenses

Voice Mill is [MIT licensed](LICENSE). Third-party code, wordlists, and model notices live in [App/Notices.txt](App/Notices.txt).

[Privacy Policy](PRIVACY.md) · [Decoder benchmarks](Tests/DecoderLab/README.md) · [Formatting benchmarks](Tests/FormatLab/README.md) · [Parakeet](Tools/model.json) · [Nemotron](Tools/nemotron.json)
