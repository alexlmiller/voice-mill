# Voice Mill Privacy Policy

Voice Mill is an on-device iOS keyboard and dictation app. It sends no audio, keystrokes, typed text, or dictionary entries to any server.

## Data processed on your device

- **Dictation audio:** Captured only while the microphone is active (up to one minute per recording) and transcribed locally using on-device speech models. Audio stays in memory and is never saved to disk or uploaded.
- **Model downloads:** On first launch (or when enabling optional Nemotron streaming in **Advanced**), the app downloads the SHA-256-verified speech model archive once over HTTPS from GitHub Releases into the shared App Group container so app updates do not re-download models. No account, device identifier, or user data is sent with the request. If you choose to download Apple's optional offline speech model, iOS contacts Apple to fetch that system asset.
- **Allow Full Access:** Used solely so the keyboard extension can communicate with Voice Mill's local Audio Unit speech extension, read downloaded models from the shared App Group container, and share settings, custom replacements, and calibration data with the main app via the device Keychain.
- **Dictionary & learned words:** Custom replacements and up to 64 locally learned words are stored only in your device Keychain. You can disable learning or delete entries anytime in **Dictionary**.
- **Typing calibration:** Up to 32 practice results and per-layout key patterns are stored locally on your device. You can delete all calibration data anytime in **Typing calibration → Reset calibration**.
- **Local diagnostics (optional):** Off by default. If you enable local tracking under **Advanced**, Voice Mill stores only aggregate counts and timing samples locally—never typed text, audio, or dictionary words.
- **Sharing:** Voice Mill never shares data automatically. Calibration and diagnostic exports happen only when you tap a Share button.

## Contact

Questions or privacy inquiries: feedback@blackboxin.com
