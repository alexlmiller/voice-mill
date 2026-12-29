# Voice Mill

US English iPhone keyboard (iOS 26+) and native macOS voice-writing app (macOS 26+) powered by offline on-device speech recognition (Fluid Speech and streaming Nemotron) and on-device formatting.

- **TestFlight (iOS):** Join the [public beta](https://testflight.apple.com/join/tsF3b3DD).
- **Offline & private:** All typing, calibration, speech recognition, and formatting run on device. On iOS, speech models download once over HTTPS from Voice Mill's Cloudflare R2 CDN (with pinned Hugging Face fallback, SHA-256 verified) into the shared App Group container so app updates stay small (~28 MB). See [PRIVACY.md](PRIVACY.md).
- **Requirements:** iOS 26+ (~28 MB app download + ~235 MB one-time Fluid Speech Mini download, optional Fluid Speech Pro 558 MB or Nemotron 553 MB downloads, and **Allow Full Access**) or macOS 26+ (self-contained Mac app with **Microphone** + **Accessibility**).

## Try it with an agent

```text
Read AGENTS.md in https://github.com/alexlmiller/voice-mill first.
Help me try Voice Mill on macOS from a local build and show me the onboarding steps.
Explain model downloads first and ask before installing anything or granting permissions.
```

## Setup (iOS)

1. Open Voice Mill — it downloads the Fluid Speech Mini model automatically — and tap **Allow microphone**.
2. Go to **Settings → General → Keyboard → Keyboards → Add New Keyboard → Voice Mill**, then enable **Allow Full Access**.
3. Switch to Voice Mill with the globe key. Tap the mic to start and stop, or hold to talk and release to insert.

Use **Personalization → Typing calibration** to adapt autocorrect to each screen and orientation on your iPhone, and **Dictionary** for custom replacements and learned words. Speech model downloads/selection, diagnostics, engine comparisons, and opt-in local telemetry live under **Advanced**.

## Setup (macOS)

1. Run `make model mac-format-model` and `make mac-install` (builds Release and installs `/Applications/Voice Mill.app`, signed with `.local/release.xcconfig` when present).
2. Complete onboarding to grant **Microphone** and **Accessibility** permissions.
3. Hold `Right ⌥` (customizable to `Fn / 🌐`, chords, or combos in **Settings**) to speak and release to insert, or double-tap for hands-free continuous dictation (tap again to finish, `Esc` to cancel, `⌃⌘V` to paste last).

Configure per-app formatting **Styles**, **Dictionary**, **Snippets**, and local **History / Privacy Mode** from the menu bar icon or main window.

## Build

Requires Xcode 27.3+, Python 3.10+, and Node.

```sh
make model format-model mac-format-model  # Download and verify speech and formatting models
make check                 # Run privacy check, unit tests (iOS + Mac), and iOS + Mac builds
```

For release archives, run `make package-models`.

For signed device, Mac, or TestFlight builds, put local signing overrides in gitignored `.local/release.xcconfig` (`VOICEMILL_BASE_ID`, `DEVELOPMENT_TEAM`, `VOICEMILL_MODEL_BASE_URL` using `https:/$()/...` so `//` isn't treated as a comment, and optional `VOICEMILL_PROFILE_{APP,KEYBOARD,SPEECH}`). Never commit signing files, keys, or personal data (`make privacy-check` enforces this).

Run `make cleanup` to reclaim disposable `.build/` caches.

## Docs & Licenses

Voice Mill is [MIT licensed](LICENSE). Third-party code, wordlists, and model notices live in [App/Notices.txt](App/Notices.txt).

[Privacy Policy](PRIVACY.md) · [Decoder benchmarks](Tests/DecoderLab/README.md) · [Formatting benchmarks](Tests/FormatLab/README.md) · [Fluid Speech Mini](Tools/fluid-speech-mini.json) · [Fluid Speech Pro](Tools/fluid-speech-pro.json) · [Nemotron](Tools/nemotron.json)
