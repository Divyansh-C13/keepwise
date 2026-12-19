# Keepwise

**Sort a lifetime of photos and files into keep, review and junk, on your Mac.**

[![CI](https://github.com/Divyansh-C13/keepwise/actions/workflows/ci.yml/badge.svg)](https://github.com/Divyansh-C13/keepwise/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-black)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)

<p align="center">
  <a href="https://github.com/Divyansh-C13/keepwise/releases/latest/download/Keepwise.zip"><img src="https://img.shields.io/badge/Download%20for%20macOS-Keepwise.zip-2f6feb?style=for-the-badge&logo=apple&logoColor=white" alt="Download Keepwise for macOS"></a>
  <br>
  <sub>Free · macOS 15 or later · Apple Silicon and Intel · <a href="#install">first-open steps</a></sub>
</p>

<p align="center">
  <img src="docs/images/walkthrough.gif" width="900" alt="Keepwise walkthrough: cleanup suggestions, folder review, reasons for each suggestion, exact copies, documents and leftover downloads">
</p>

Keepwise is a native macOS app for the folders nobody wants to sort: phone backups, old laptops, WhatsApp dumps, restored drives. It looks at every photo, video and file, groups copies and near-copies, and suggests **keep**, **review**, **junk**, **document** or **duplicate**, with a short reason you can check. Most of the work happens on your Mac. Cloud AI is optional.

Keepwise never deletes anything on its own. When you clean up, it moves files to a folder you choose and writes an undo log first.

## Features

- **Everything, not just photos.** Photos, videos, PDFs, Office files, spreadsheets, text, audio, archives and installers, from internal disks, external drives and network folders.
- **On-device analysis.** Dates and GPS, text in images, faces and people, screenshots and WhatsApp forwards, exact and near duplicates, documents and expiry dates.
- **Folders as one item.** Code projects, `node_modules`, app bundles, caches and restored Mac libraries are judged as a single item instead of thousands of files.
- **Optional cloud AI.** Google Gemini (free tier, several accounts rotated) or Anthropic Claude, with a daily budget. **Local Only** turns every cloud call off.
- **Privacy rules.** Keys, passwords, contacts, calendars, shell histories and other private files are recognised and never sent to AI.
- **Drives that come and go.** Drives are recognised by volume ID, so a renamed or remounted drive keeps its choices and AI results. Folders can be moved or renamed too.
- **Safe cleanup.** Moves instead of deletes, a preview before every move, and one-click undo.
- **Command line and MCP.** The same library is available from the `keepwise` CLI and from AI assistants through the `keepwise-mcp` server.

## Privacy and safety

- The library is a SQLite file in `~/Library/Application Support/Keepwise`. Nothing leaves your Mac unless you turn on a cloud AI service.
- With cloud AI on, a file is sent as a downscaled preview with its date, general region and redacted extracted text. Files the privacy rules hold back are never sent.
- API keys live in the macOS Keychain, never in the repository, settings files or logs.
- Files are never modified, and only ever moved or trashed when you ask.

See [SECURITY.md](SECURITY.md) for details and how to report a problem.

## Screenshots

<p align="center">
  <img src="docs/images/home.png" width="49%" alt="Home: cleanup suggestions, exact copies and installers">
  <img src="docs/images/details.png" width="49%" alt="A blurry photo with the reason it is suggested for cleanup">
</p>
<p align="center">
  <img src="docs/images/docs.png" width="60%" alt="Documents recognised as insurance, utility bill and rent agreement">
</p>

<sub>Screenshots use a sample library: free stock photos from <a href="https://unsplash.com">Unsplash</a> (via <a href="https://picsum.photos">Lorem Picsum</a>) and made-up documents.</sub>

## Install

1. [Download Keepwise.zip](https://github.com/Divyansh-C13/keepwise/releases/latest/download/Keepwise.zip) from the [latest release](https://github.com/Divyansh-C13/keepwise/releases/latest).
2. Double-click the zip, then drag **Keepwise** into your **Applications** folder.
3. Open Keepwise. The first time, macOS says it *could not verify Keepwise is free of malware*, because the app is not signed with a paid Apple developer certificate. Click **Done**, then open **System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to the Keepwise message. You only do this once.

Requires macOS 15 Sequoia or later, on an Apple Silicon or Intel Mac. The download does not include the optional face recognition models (see below). Each release lists the zip's SHA-256 checksum if you want to verify it.

The `keepwise` and `keepwise-mcp` tools are inside the app at `/Applications/Keepwise.app/Contents/Helpers/`.

### Build from source

You need Xcode 16 or later (Swift 6 toolchain).

```bash
git clone https://github.com/Divyansh-C13/keepwise.git
cd keepwise
./scripts/package-app.sh
```

This builds everything in release mode, installs `~/Applications/Keepwise.app` (ad-hoc signed) and puts the `keepwise` and `keepwise-mcp` command-line tools in `./bin`.

To build without installing:

```bash
swift build -c release
```

To build the same universal, ad-hoc signed `dist/Keepwise.zip` that releases ship:

```bash
./scripts/build-release.sh 0.1.0
```

## Getting started

1. Open Keepwise and add a folder or drive. The first scan reads every file on your Mac and can take a while on big drives.
2. Browse the suggestions. Each file shows why it got its verdict, and you can change any verdict.
3. Optional: turn on an AI service in **Settings → AI Assistant** for better keep/junk calls and short descriptions.
4. When you are happy, open **Suggested Cleanup** and choose **Move to Cleanup…** to move junk to a folder you pick. Each batch can be undone from **Activity**, or sent to the Trash there once you are sure.

## Cloud AI (optional)

Open **Settings → AI Assistant**, pick Google Gemini or Anthropic Claude, and paste your API key. It is saved in the macOS Keychain.

If you build from source, you can also add keys from the terminal (they never appear in shell history):

```bash
./scripts/add-gemini-key.sh acct1     # Google Gemini, one per account
./scripts/add-claude-key.sh           # Anthropic Claude
```

For several Gemini accounts, copy `config/accounts.example.json` to `config/accounts.json` and list them. Then pick the service in **Settings → AI Assistant**.

## Face recognition models (optional)

Keepwise can recognise people with an ArcFace model from [InsightFace](https://github.com/deepinsight/insightface). The models are **not included**: InsightFace's pretrained models are licensed for non-commercial research use only. If that licence suits you, convert one yourself:

```bash
pip install torch onnx onnxruntime onnx2torch coremltools pillow
python3 tools/convert_face_model.py w600k_r50.onnx \
  ~/Library/Application\ Support/Keepwise/models/w600k_r50.mlpackage
```

Without a model, everything else works and faces are still detected.

## Command line

```bash
bin/keepwise scan ~/Pictures          # index a folder
bin/keepwise stats                    # what is in the library
bin/keepwise analyze --limit 100      # AI check (asks before sending anything)
bin/keepwise safe-to-clear            # junk that is safe to move
bin/keepwise move --to /Volumes/Spare/Cleanup --verdict junk
bin/keepwise undo /Volumes/Spare/Cleanup/keepwise-moves-….jsonl
```

Run `bin/keepwise` with no arguments for every command.

## MCP server

`keepwise-mcp` lets AI assistants such as Claude Code or Claude Desktop browse the library and, with your approval, change it. Start with `--read-only`. See [MCP.md](MCP.md).

## Project layout

| Path | What it is |
|---|---|
| `Sources/KeepwiseCore` | Scanning, rules, AI pipeline, database: everything shared |
| `Sources/KeepwiseApp` | The SwiftUI app |
| `Sources/keepwise` | Command-line tool |
| `Sources/keepwise-mcp` | MCP server |
| `Tests/KeepwiseTests` | Regression checks (`swift run KeepwiseTests`) |
| `scripts/` | Packaging and key setup |
| `tools/` | Optional Python helpers (face model conversion, Google Takeout) |

## Contributing

Contributions are welcome: bug reports, ideas and pull requests. Please read [CONTRIBUTING.md](CONTRIBUTING.md) first, and follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Coming from PhotoSense?

Keepwise was called PhotoSense before it was open-sourced. An existing PhotoSense library, its Keychain keys and its `.photosense` folder markers are picked up automatically. Nothing needs to be moved.

## License

Keepwise is released under the [MIT License](LICENSE).

Face recognition models from InsightFace, if you add them, have their own non-commercial licence.
