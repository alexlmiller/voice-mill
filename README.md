# Voice Mill

Dictate in US English on iPhone or Mac. Speech recognition and formatting run on your device after the models download. [How Voice Mill handles your data](PRIVACY.md)

<img src="docs/dictation.png" width="390" alt="Voice Mill on Mac showing a six-second hands-free recording and a sample grocery reminder in the live transcript">

## Setup (iOS)

1. On iOS 26 or later, join the [TestFlight beta](https://testflight.apple.com/join/tsF3b3DD). Open Voice Mill, wait for Fluid Speech Mini to download (about 235 MB) and tap **Allow microphone**.
2. In **Settings → General → Keyboard → Keyboards → Add New Keyboard**, add Voice Mill and enable **Allow Full Access** so the keyboard can use the local speech extension and shared models.
3. Switch keyboards with the globe key. Hold the mic while speaking and release to insert text. You can also tap to start and stop.

Tap the keyboard icon at the right of the suggestions to collapse the keys. In URL fields, look beside the mic. Tap **Talk** to dictate. Backspace and Return work without expanding the keyboard. Hold Backspace to keep deleting. Tap the far-right keyboard icon to type again. Voice Mill remembers your choice.

Tap the smiley to browse emoji, then the magnifying glass to search. Pick an emoji or tap × to return to **Talk**.

The keyboard can join a sentence split by a pause. To correct a time, weekday or small count, say “Meet at three, actually make it four” or “Bring three tickets, make that five.” Keep the correction at the end. The keyboard leaves uncertain changes, such as replacing a name or address, for you to edit.

Choose optional Fluid Speech Pro or Nemotron downloads in **Advanced**.

### Meetings in local builds

Open [Meetings](Meetings/README.md) for speaker identification, transcription and saved meetings. On iPhone, keyboard setup and personalization are under **Settings**.

### Calibrate and share results

Open **Personalization → Typing calibration** for each layout. Results stay on the phone unless you share them. Review practice text before sharing.

## Try it with an agent

```text
Open https://api.github.com/repositories/1504630088 and use its clone_url
to check out Voice Mill if needed. Read AGENTS.md first.
On my Mac, explain the downloads and build Voice Mill locally. Show me onboarding.
Stop before installation or permission changes and tell me how to quit.
```

## Smart Clean

On iPhone, enable **Settings → Dictation → Smart Clean** in Voice Mill. On Mac, choose **Smart Clean** for the destination app. Try saying “First, wash the brushes. Second, dry them. Third, put them away.” You’ll get three numbered steps. For explicit bullets, say “bullet point” and “next bullet.”

Smart Clean runs when you finish dictating. It keeps your phrasing, separates clear topic changes and resolves narrow corrections like “meet at three, actually make it four.” For recurring recognition errors, add a phrase to your dictionary. For example, replacing “printer cue” with “printer queue” leaves “my cue” alone.

## Setup (macOS)

On macOS 26 or later with the [build tools](#build), run `make model mac-format-model`, then `make mac-run`. This opens the local build. **Microphone** and **Accessibility** let Voice Mill hear you and insert text. Once enabled, hold **Right Option** to dictate and release to insert. Press **Esc** to cancel.

With **Fast Smart Clean** on, Voice Mill skips AI when local rules already found a clear layout. Otherwise it gives the optional AI pass up to 650 ms during final formatting, or 2.4 seconds for dictations of 28 words or more and possible spoken corrections. If it runs late, you still get local punctuation, dictionary replacements and spoken commands. Turn Fast Smart Clean off to wait for the full AI pass.

`make mac-install` replaces the copy in Applications. In Settings, enable **Zero-Retention Privacy Mode** to keep transcripts off disk.

## Build

Use Xcode 27.3+, Python 3.10+ and Node. See the [Makefile](Makefile) and [development guide](AGENTS.md) for checks and signing.

## Docs & Licenses

Voice Mill is [MIT licensed](LICENSE). Third-party code, wordlists, and model notices live in [App/Notices.txt](App/Notices.txt).

[Privacy Policy](PRIVACY.md) · [Decoder benchmarks](Tests/DecoderLab/README.md) · [Formatting benchmarks](Tests/FormatLab/README.md) · [Vocabulary benchmarks](Tests/VocabularyLab/README.md) · [Fluid Speech Mini](Tools/fluid-speech-mini.json) · [Fluid Speech Pro](Tools/fluid-speech-pro.json) · [Nemotron](Tools/nemotron.json)
