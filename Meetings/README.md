# Meetings

Open **Meetings** in the Mac sidebar or iPhone app. The first transcription downloads about 250 MB of speech and speaker models from Hugging Face. Import a short WAV before going offline. The original stays untouched.

Ask everyone before recording. For a browser call, close other audible tabs and use headphones. macOS may request Screen & System Audio Recording. Voice Mill captures **the entire selected browser** and a separate microphone track. Muting in Meet leaves this microphone on. For a room meeting, use the iPhone app or choose **In person** on Mac.

Stop recording and keep the app open for transcription. Listen to an example and name the speaker. Choose **Next speaker** or **View transcript**. Use the pencil to move one line to another speaker or add a new speaker. Settings → Resume meeting review brings you back to the same speaker.

Edit the title before finishing. Copy uses the entire transcript in time order. **Finish** saves the text and deletes the temporary recording. Discard removes both. Quitting before you finish loses the review. For deletion and sync details, see [privacy](../PRIVACY.md).

## Local verification

Use the [normal build](../README.md#build). Launch Debug with `--meeting-sample` for a silent example, temporary library and private clipboard. Add `--verify` on Mac to exercise Settings, review, saving, copying and audio cleanup. Use an isolated bundle ID.

Default builds use local storage. To generate optional iCloud entitlements, run `MILL_MEETING_ICLOUD=1 python3 Tools/project.py`. Both targets need the same provisioned `iCloud.$(VOICEMILL_BASE_ID).meetings` container. Signing and verification on two real devices are separate steps. Run `python3 Tools/project.py` without overrides to restore neutral defaults.
