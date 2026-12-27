# Voice Mill Privacy Policy

Voice Mill is an on-device iOS keyboard and macOS voice-writing app. It sends no audio, keystrokes, typed text, transcripts, or dictionary entries to any server.

## Data processed on your device

- **Dictation audio:** Captured only while the microphone is active (up to one minute on iOS; configurable up to 20–30 minutes on macOS) and transcribed locally using on-device speech models. Audio stays in memory and is never saved to disk or uploaded.
- **Model downloads:** On first launch (or when downloading optional Fluid Speech Pro or Nemotron models in **Advanced**), Voice Mill downloads the SHA-256-verified speech model archive once over HTTPS from Voice Mill's Cloudflare R2 CDN (with pinned Hugging Face fallback) into the shared App Group container on iOS (or Application Support on macOS) so app updates do not re-download models. No account, device identifier, or user data is sent with the request. If you choose to download Apple's optional offline speech model, Apple's OS fetches that system asset.
- **Allow Full Access (iOS):** Used solely so the keyboard extension can communicate with Voice Mill's local Audio Unit speech extension, read downloaded models from the shared App Group container, and share settings, custom replacements, and calibration data with the main app via the device Keychain.
- **Accessibility (macOS):** Used solely to detect your global dictation hotkey, inspect up to 32 characters around the focused cursor in memory for spacing/casing, and insert formatted text via transient pasteboard restore. Surrounding document text is never stored or logged.
- **Local dictation history (macOS):** Stored only locally on your Mac (default: auto-pruned at 7 days / 100 items) so long dictations can be recovered or re-formatted. Enable **Zero-Retention Privacy Mode** or set retention to **Off** in Settings to prevent saving transcripts to disk.
- **Dictionary, snippets & learned words:** Custom replacements, snippets, and learned words stay strictly local on your device. You can delete entries anytime in **Dictionary** or **Snippets**.
- **Typing calibration (iOS):** Up to 32 practice results and per-layout key patterns are stored locally on your device. You can delete all calibration data anytime in **Typing calibration → Reset calibration**.
- **Local diagnostics (optional):** Off by default. If you enable local tracking under **Advanced**, Voice Mill stores only aggregate counts and timing samples locally—never typed text, audio, or dictionary words.
- **Sharing:** Voice Mill never shares data automatically. Calibration and diagnostic exports happen only when you tap a Share button.

## Contact

Questions or privacy inquiries: feedback@blackboxin.com
