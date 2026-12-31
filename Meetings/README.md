# Voice Mill Meetings lab

This prototype runs separately from dictation. It needs about 250 MB of speech and speaker models from Hugging Face on first transcription. Try a short, consented WAV first so the models are ready before recording offline.

- On Mac, choose a browser for a call. macOS may request Screen & System Audio Recording. The lab saves audio from the entire browser and the microphone separately. Close other audible tabs and wear headphones. Muting in Meet leaves the lab microphone on.
- For a room meeting, start recording in the iPhone app or choose **In person** on Mac. Ask everyone before recording. Keep the app open for transcription.
- Play a timestamp to check the voice. Name each speaker once. Use the pencil to move one line to another speaker or add someone the model missed. The transcript always saves in time order.

**Save transcript and delete audio** writes the named transcript to the local library. **Discard meeting** removes the temporary audio without saving. Imported originals stay untouched. Quitting loses unfinished work. The next ordinary launch clears leftover session audio. Copy uses the system clipboard, which may sync across your devices.

The local build has no live iCloud access. In a provisioned build, opting in syncs all saved transcripts and deletions through a shared private iCloud container. Audio and voice profiles never sync. Turning off sync keeps existing copies. Delete a saved transcript with a swipe or its context menu.

## Build locally

Use the [project prerequisites](../README.md#build). This lab uses FluidAudio directly. The normal project and its model downloads are separate.

```sh
: "${DEV_BUILD_ROOT:?Set DEV_BUILD_ROOT to an external build directory}"
export FLUID_AUDIO_PATH="$DEV_BUILD_ROOT/meeting-lab/FluidAudio"
git clone https://github.com/FluidInference/FluidAudio.git "$FLUID_AUDIO_PATH"
git -C "$FLUID_AUDIO_PATH" checkout --detach 07346bf506b60968f88054d58d21e2e0fd66417a
MILL_MEETING_LAB=1 python3 Tools/project.py
xcodebuild -project .local/MeetingLab.xcodeproj -scheme MeetingLabMac \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$DEV_BUILD_ROOT/meeting-lab/mac" CODE_SIGNING_ALLOWED=NO build
```

For iPhone use scheme `MeetingLabApp`, destination `generic/platform=iOS Simulator` and separate DerivedData. Launch Debug with `--sample` to exercise naming, correction, saving and copying with three silent example turns and a private test clipboard. Add `--verify` on Mac to check the saved text and audio deletion automatically.

Only generate the optional iCloud entitlements with `MILL_MEETING_ICLOUD=1` alongside `MILL_MEETING_LAB=1`. Both targets need a provisioned shared container matching `iCloud.$(VOICEMILL_BASE_ID).meetings`. Signing and live setup are deferred. Regenerate without either flag for ordinary Voice Mill development.
