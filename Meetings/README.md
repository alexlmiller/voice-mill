# Meetings

Open **Meetings** in the Mac sidebar or iPhone app. The first transcription downloads about 250 MB of speech and speaker models from Hugging Face. Use the More menu to import a short WAV before going offline. The original stays untouched.

Ask everyone before recording. For a browser call, close other audible tabs and use headphones. macOS may request Screen & System Audio Recording. Voice Mill captures **the entire selected browser** and a separate microphone track. Muting in Meet leaves this microphone on. For a room meeting, use the iPhone app or choose **In person** on Mac.

Choose **Pause** to leave a section out of the recording. On a browser call, both tracks pause together. The system capture indicator can stay on. Choose **Stop & transcribe** and keep the app open until speaker review appears.

Listen to each voice. Choose **Another clip** if the first sample is unclear. Name each speaker once or use **Merge with** for duplicate voices. In the transcript, select a timestamp to listen, a name to rename that speaker throughout the meeting, or the pencil to correct one line. Copy includes the entire conversation even during a search.

**Finish review** saves the transcript and deletes temporary audio. Discard removes the draft and audio. If you quit during review, Voice Mill recovers the draft locally without audio. Reopen saved meetings to search or correct them. See [privacy](../PRIVACY.md) for sync and deletion details.

## Local verification

Use the [normal build](../README.md#build). Launch Debug with `--meeting-sample` for a silent example, temporary library and private clipboard. Add `--verify` on Mac to exercise Settings, review, saving, copying and audio cleanup. Use an isolated bundle ID.

Default builds use local storage. To generate optional iCloud entitlements, run `MILL_MEETING_ICLOUD=1 python3 Tools/project.py`. Both targets need the same provisioned `iCloud.$(VOICEMILL_BASE_ID).meetings` container. Signing and verification on two real devices are separate steps. Run `python3 Tools/project.py` without overrides to restore neutral defaults.
