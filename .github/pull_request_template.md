## What this changes

<!-- One or two sentences. Link the issue it fixes: "Fixes #123". -->

## How it was checked

- [ ] `swift run KeepwiseTests`
- [ ] `swift build -c release`
- [ ] `git diff --check`
- [ ] Tried in the app on a disposable library (`KEEPWISE_DB=/tmp/…`), for UI or file-moving changes

## Safety

- [ ] Originals are never modified or deleted, and undo still works (if file actions changed)
- [ ] Nothing new is sent to a cloud service while Local Only is on or for private files
- [ ] No keys, `config/accounts.json`, `*.sqlite` files or personal media included
- [ ] `CHANGELOG.md` updated for user-visible changes
