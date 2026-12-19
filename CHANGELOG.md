# Changelog

All notable changes to Keepwise are listed here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [0.1.0] - 2026-12-19

### Added
- First public release of Keepwise (previously developed privately as PhotoSense).
- Native SwiftUI app, `keepwise` command-line tool and `keepwise-mcp` MCP server sharing one SQLite library.
- On-device analysis: EXIF and GPS, text recognition, faces and people, exact and near duplicates, screenshots, documents and expiry dates.
- Optional cloud AI with Google Gemini (free tier, several accounts) or Anthropic Claude, with a daily budget and Local Only mode.
- `analyze --fill-descriptions` to fill in missing AI descriptions without redoing decisions.
- Privacy rules that keep secrets, contacts, shell histories and other private files away from AI.
- Safe cleanup: files are moved, never deleted, with an undo log written first.
- Downloadable app: a universal (Apple Silicon and Intel) `Keepwise.zip` on each GitHub release, built by CI.

### Changed
- Renamed from PhotoSense. Existing libraries, Keychain keys and folder markers from PhotoSense keep working.

[Unreleased]: https://github.com/Divyansh-C13/keepwise/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/Divyansh-C13/keepwise/releases/tag/v0.1.0
