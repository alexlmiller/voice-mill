# Working on Voice Mill

Single-repository setup for Voice Mill (MIT). Keep all tracked files neutral and free of personal data.

## Boundaries

- Never commit personal names, bundle IDs, team IDs, provisioning profiles, device UDIDs, App Store Connect IDs, or report keys (`make privacy-check` and `.git/hooks/pre-commit` enforce this).
- Local signing and release overrides live in gitignored `.local/` (`local.mk`, `release.xcconfig`, `personal.xcconfig`, `Export-*.plist`, `config.json`, `privacy.json`).
- Build TestFlight releases with `make archive` (never `make personal-archive`) and verify with `make testflight-export` (`Tools/testflight.py`) before uploading.

## Commands

- `make check` — privacy check, context model check, unit tests, model SHA-256 checks, `plutil -lint`, and `make sim`.
- `make spatial-test` / `make shadow-test` — fast decoder tests.
- `make decoder-lab-test` / `make format-lab-verify` — pinned benchmark harnesses.
- Run `python3 Tools/project.py` after adding or removing Swift source files (keep defaults neutral).
- Run `make cleanup` to prune disposable `.build/` caches while retaining rollback packages and models.
