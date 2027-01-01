# Voice Mill Privacy Policy

Voice Mill transcribes speech on your iPhone or Mac. Dictation audio, keystrokes, typed text and dictionary entries stay on your device. Meeting transcripts stay local unless you enable iCloud sync or share them.

## Meetings

- Voice Mill records your microphone and, for a Mac browser call, audio from all tabs of the selected browser. The microphone records independently of the mute button in your call. No screen video is saved.
- Meeting audio and imported working copies stay in temporary local files for playback and transcription. Finishing review or discarding the meeting deletes those files. If the app quits unexpectedly, it attempts cleanup on the next launch. Imported originals remain unchanged.
- Once transcription completes, Voice Mill keeps a local recovery draft until you save or discard it. Drafts do not sync. If recovery fails, an unreadable draft may remain in local storage.
- Speaker labels apply to one meeting. Voice Mill saves the title, date and timestamped transcript with speaker names in a local library separate from dictation history. Swipe or use the context menu in the list of saved transcripts to delete one.
- In iCloud-enabled builds, opting in syncs existing and future saved meetings and deletions through your iCloud account. Audio never syncs. Editing the same transcript offline on two devices may produce two copies so both edits survive. Turning sync off leaves existing copies in place. A deletion marker containing the meeting ID prevents an offline copy from restoring deleted text.
- Copy puts text on the system clipboard, which may be available on your other devices. The first meeting transcription downloads separate speech and speaker models from Hugging Face.

## Data processed on your device

- **Dictation audio:** Captured only while the microphone is active (up to one minute on iOS; configurable up to 20–30 minutes on macOS) and transcribed locally using on-device speech models. Audio stays in memory and is never saved to disk or uploaded.
- **Model downloads:** On first launch (or when downloading optional Fluid Speech Pro or Nemotron models in **Advanced**), Voice Mill downloads the SHA-256-verified speech model archive once over HTTPS from Voice Mill's Cloudflare R2 CDN (with pinned Hugging Face fallback) into the shared App Group container on iOS (or Application Support on macOS) so app updates do not re-download models. No account, device identifier, or user data is sent with the request. If you choose to download Apple's optional offline speech model, Apple's OS fetches that system asset.
- **Allow Full Access (iOS):** Used solely so the keyboard extension can communicate with Voice Mill's local Audio Unit speech extension, read downloaded models from the shared App Group container, and share settings, custom replacements, and calibration data with the main app via the device Keychain.
- **Accessibility (macOS):** Used for your global dictation hotkey, cursor context, inserting formatted text and optional edit measurement. With measurement on, Voice Mill checks the dictated span and up to 32 UTF-16 units on each side in the focused field for up to 30 seconds. Zero-Retention Privacy Mode pauses measurement. Surrounding document text is never stored or logged.
- **Local dictation history (macOS):** Stored only locally on your Mac (default: auto-pruned at 7 days / 100 items) so long dictations can be recovered or re-formatted. Enable **Zero-Retention Privacy Mode** or set retention to **Off** in Settings to prevent saving transcripts to disk.
- **Dictionary, snippets & learned words:** Custom replacements, snippets, and learned words stay strictly local on your device. You can delete entries anytime in **Dictionary** or **Snippets**.
- **Typing calibration (iOS):** Up to 32 practice results and per-layout key patterns are stored locally on your device. You can delete all calibration data anytime in **Typing calibration → Reset calibration**.
- **Local diagnostics (optional):** Off by default. On iPhone, **Advanced → Track corrections locally** compares edits for up to 30 seconds on the same keyboard and field. It saves counts, ratings, timing samples and status codes. On Mac, **Settings → Privacy & Permissions → Measure dictation edits** saves aggregate counts only. Neither saves the text being compared. You can clear counts on each device.
- **Sharing:** Sharing a transcript with other people requires an explicit action. Calibration and diagnostic exports happen only when you tap a Share button.

## Contact

Questions or privacy inquiries: feedback@blackboxin.com
