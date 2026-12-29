# Working on Voice Mill

## Set up and run

On macOS 26+ with Xcode 27.3+, Python 3.10+ and Node, run `make model mac-format-model` for the large model downloads, then `make mac-run` to open the build without installing it. On a fresh profile, check that onboarding appears. On an existing profile, look for **Re-run Onboarding** in Settings. Stop before granting Microphone or Accessibility access unless approved. Choose **Quit Voice Mill** to exit. For changes, follow the [full build steps](README.md#build) before running `make check`.

## Development

Single-repository setup for Voice Mill (MIT). Keep all tracked files neutral and free of personal data.

## Boundaries

- Never commit personal names, bundle IDs, team IDs, provisioning profiles, device UDIDs, App Store Connect IDs, or report keys (`make privacy-check` and `.git/hooks/pre-commit` enforce this).
- Local signing and release overrides live in gitignored `.local/` (`local.mk`, `release.xcconfig`, `personal.xcconfig`, `Export-*.plist`, `config.json`, `privacy.json`).
- Build TestFlight releases with `make archive` (never `make personal-archive`) and verify with `make testflight-export` (`Tools/testflight.py`) before uploading.

## Commands

- `make check` — privacy check, context model check, unit tests, model SHA-256 checks, `plutil -lint`, and iOS simulator and Mac builds.
- `make spatial-test` / `make shadow-test` — fast decoder tests.
- `make decoder-lab-test` / `make format-lab-verify` — pinned benchmark harnesses.
- Run `python3 Tools/project.py` after adding or removing Swift source files (keep defaults neutral).
- Run `make cleanup` to prune disposable `.build/` caches while retaining rollback packages and models.
