# Contributing to Keepwise

Thanks for helping! Keepwise handles people's irreplaceable photos and documents, so the bar for safety is high, but every kind of contribution is welcome: bug reports, ideas, docs, tests and code.

## Ways to help

- **Report a bug** with the [bug report form](https://github.com/Divyansh-C13/keepwise/issues/new?template=bug_report.yml). Never attach personal photos, documents or your library file; describe the file instead (type, size, where it came from).
- **Suggest a feature** with the [feature request form](https://github.com/Divyansh-C13/keepwise/issues/new?template=feature_request.yml), or start a thread in [Discussions](https://github.com/Divyansh-C13/keepwise/discussions).
- **Security problems** go through private reporting, not issues. See [SECURITY.md](SECURITY.md).
- **Pick an issue** labelled `good first issue` or `help wanted`, and leave a comment so nobody duplicates the work.

## Development setup

You need macOS 15 or later and Xcode 16 or later.

```bash
git clone https://github.com/Divyansh-C13/keepwise.git
cd keepwise
swift build                    # debug build of all targets
swift run KeepwiseTests        # regression checks
./scripts/package-app.sh       # release build + install ~/Applications/Keepwise.app
```

Always test against a disposable library, never your own:

```bash
KEEPWISE_DB=/tmp/keepwise-dev.sqlite swift run keepwise scan ~/Pictures/SomeTestFolder
KEEPWISE_DB=/tmp/keepwise-dev.sqlite KEEPWISE_KEYCHAIN=KeepwiseDev open ~/Applications/Keepwise.app
```

## Making a change

1. Fork the repo and branch from `main`:
   - `feat/<slug>` new capability
   - `fix/<slug>` bug, crash or edge case
   - `perf/<slug>` speed or memory
   - `chore/<slug>` docs, build, tests, tooling
2. Keep each pull request focused on one change.
3. Write clear, imperative commit subjects, e.g. `Guard zero EXIF exposure time in Inspector`.
4. Add a regression check in `Tests/KeepwiseTests` for every bug fix or rule change.

## Before you open a pull request

- [ ] `swift run KeepwiseTests` passes
- [ ] `swift build -c release` succeeds for all targets
- [ ] `git diff --check` is clean
- [ ] UI or file-moving changes were tried on a disposable library (`KEEPWISE_DB=/tmp/…`)
- [ ] `CHANGELOG.md` has a line under **Unreleased** for user-visible changes

## Safety rules for code

- Never delete or modify a user's original file. File actions move, write an undo log first, and must be undoable.
- Nothing may reach a cloud service while **Local Only** is on, or for a file the privacy rules hold back.
- API keys stay in the Keychain. Never log, print, write or pass them in process arguments.
- Never commit personal or machine-local data: API keys, `config/accounts.json`, `*.sqlite*` files, `models/`, `build/`, `bin/`, or personal media.

## Code style

Follow the style of the code around you: Swift 6, SwiftUI, small focused types, comments that explain *why*. Prefer clear user-facing wording over technical jargon in the app.

## License

By contributing, you agree that your contributions are licensed under the [MIT License](LICENSE).

## Releasing (maintainer)

1. Once only: run `./scripts/setup-updates.sh` and commit `Sources/KeepwiseCore/UpdateKey.swift`. It makes the key that signs updates, keeps it in your Keychain and gives GitHub Actions a copy. Without it, installed copies announce a new version but cannot install it.
2. In `CHANGELOG.md`, rename **Unreleased** to the version and date, and start a new **Unreleased**. That section is what people see in Software Update, so write it for them.
3. Push a tag such as `v0.2.0`. The release workflow runs the checks, builds `Keepwise.zip` and publishes it with a signed `update.json`. Installed copies pick it up within a day.
