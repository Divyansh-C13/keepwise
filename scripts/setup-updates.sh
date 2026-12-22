#!/bin/zsh
# Run once, on the maintainer's Mac: turns on automatic updates for the releases that follow.
# Makes a signing key in your login Keychain, gives GitHub Actions a copy (the UPDATE_SIGNING_KEY secret) and writes the
# public half into Sources/KeepwiseCore/UpdateKey.swift. Safe to run again: the same key is kept.
# Keep the Keychain item: without it, installed copies can't be updated automatically any more.
set -euo pipefail
cd "${0:A:h}/.."
REPO=$(gh repo view --json nameWithOwner -q .nameWithOwner)
PUBLIC=$(swift scripts/update-key.swift new)
swift scripts/update-key.swift private | gh secret set UPDATE_SIGNING_KEY -R "$REPO"
sed -i '' "s|trusted: \[String\] = \[.*\]|trusted: [String] = [\"$PUBLIC\"]|" Sources/KeepwiseCore/UpdateKey.swift
grep -q "$PUBLIC" Sources/KeepwiseCore/UpdateKey.swift
echo "Automatic updates are set up for $REPO. Commit Sources/KeepwiseCore/UpdateKey.swift: the next release is the first one that can update itself."
