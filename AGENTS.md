# Voice Mill

## Set up and run

Follow [Mac setup](README.md#setup-macos). Explain the large speech and formatter downloads first. Use `make mac-run` for a local build. Verify onboarding appears, or find **Re-run Onboarding** in Settings. Choose **Quit Voice Mill** to exit. Ask before installing, replacing an existing app or granting Microphone or Accessibility.

## Development

Read the [product requirements](docs/PRD.md) and [design](docs/DESIGN.md) before changing behavior.

- Keep tracked files free of personal data, identifiers, signing profiles and report keys. Run `make privacy-check`. Keep local overrides under ignored `.local/`.
- After adding or removing Swift files, run `python3 Tools/project.py` with neutral defaults.
- New model downloads use [per-checkout storage](Tools/model_storage.py) beside external scratch when available. Existing directories stay put. Reuse shared model links for checks only.
- Run `make model format-model mac-format-model` before `make check` for privacy, context, unit tests, model hashes, plist validation and both builds. Use `make spatial-test shadow-test` for quick decoder checks and `make decoder-lab-test format-lab-verify` for benchmarks. After stopping the local app and builds, run `make cleanup-storage` to discard this checkout’s scratch, including lab downloads. Keep release archives and models separate.

## Release

For signed device, Mac, or TestFlight builds, put local signing overrides in gitignored `.local/release.xcconfig` (`VOICEMILL_BASE_ID`, `DEVELOPMENT_TEAM`, `VOICEMILL_MODEL_BASE_URL` using `https:/$()/...` so `//` isn't treated as a comment, and optional `VOICEMILL_PROFILE_{APP,KEYBOARD,SPEECH}`).

Run `make package-models` for release archives.

Always use the personal variant for direct installs on the owner's iPhone Duo, including releases that also go to TestFlight. Run `make personal-archive` with `.local/personal.xcconfig`, then `make duo-export`. Install only the verified `.build/duo-export/VoiceMill.ipa` in place. Stop if personal signing or trace checks fail. Preserve existing capabilities and logging preferences. Verify the build and launch after installation.

For TestFlight use `make archive`, never `make personal-archive`. Verify with `make testflight-export` before any approved upload.
