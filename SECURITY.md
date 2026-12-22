# Security Policy

Keepwise works with people's private photos, documents and API keys, so security reports are taken seriously. Thank you for reporting responsibly.

## Supported versions

Fixes go into the latest release and the `main` branch. Older releases are not patched.

## Reporting a vulnerability

**Please do not open a public issue for security problems.**

Report privately through GitHub: go to the [Security tab](https://github.com/Divyansh-C13/keepwise/security) and choose **Report a vulnerability**. Include:

- what the problem is and what an attacker could do with it,
- steps to reproduce (a disposable library made with `KEEPWISE_DB=/tmp/test.sqlite` is ideal),
- the Keepwise version or commit and your macOS version.

You should get a first reply within 7 days. Once a fix is ready, the advisory is published with credit to you, unless you prefer to stay anonymous.

## What is in scope

- Anything that sends file contents, paths, names, faces, locations or keys somewhere the user did not choose (for example while **Local Only** is on, or for a file the privacy rules mark as private).
- Ways to make Keepwise move, overwrite or delete files the user did not approve, or to break undo.
- Exposure of API keys (they live in the macOS Keychain and must never appear in logs, files or process arguments).
- The MCP server acting without the approval steps described in [MCP.md](MCP.md), or writing while started with `--read-only`.
- Ways to make Keepwise install an update that did not come from this repository.

## How Keepwise handles data

- Everything runs on your Mac. The library is a SQLite file in `~/Library/Application Support/Keepwise`.
- Cloud AI (Google Gemini or Anthropic Claude) is optional and off until you add a key. It receives a downscaled preview, dates, the general region and redacted extracted text, never files the privacy rules hold back. **Local Only** blocks all cloud calls.
- Updates come only from this repository's releases. The app installs one by itself only if its Ed25519 signature matches the key built into the app, the download matches the signed size and SHA-256, and the new app has the same identity, a newer version and an intact code signature. Otherwise it only tells you and leaves the download to you.
- Originals are never deleted or modified. Cleanup moves files to a folder you choose and writes an undo log first.
