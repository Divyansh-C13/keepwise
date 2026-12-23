# Changelog

All notable changes to Keepwise are listed here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

### Changed
- Keepwise now keeps two copies of your library instead of up to 19: the newest daily snapshot, and the newest safety copy from before a scan, AI re-check or move. A library of 200,000 files needs about 2 GB for each. The folder you chose for daily snapshots also keeps only the newest.

### Fixed
- Safety copies made before the app was renamed counted as the newest, so they were never cleared and could push out new ones.
- A copy that was cut short is cleared, and never listed as a safety copy.

## [0.2.0] - 2026-12-22

### Added
- A setup guide on the first screen: check files **on this Mac only**, or **with AI too**. **Set Up AI** walks through choosing Gemini or Claude, getting a key, pasting it and setting a daily limit, and checks the key before saving it. It also opens from the Welcome Guide, and from Check with AI when there is no key yet.
- **What’s in This Folder…** (right-click a folder, or use the link in the folder bar): mark it as personal, a project, samples, papers or downloads, describe it in your own words, and optionally never send its files to AI. It covers the folders inside. Projects, samples and papers are never suggested for cleanup and stay out of best moments, People and the kept-photos export; search and AI use your description. Keepwise asks when a folder looks like a project. Also `keepwise folder describe` and the `describe_folder` tool for Claude.
- Automatic updates: Keepwise checks once a day, shows when a new version is out with what changed, verifies the download, and installs it when you quit or choose Restart to Update. **Check for Updates…** is in the Keepwise menu, and both steps can be turned off in Settings.
- Several Claude API keys, each with its own name and optional daily limit. When one is rate limited, out of credit or at its limit, Keepwise carries on with the next.
- **AI Usage** window: files checked, tokens and cost per day, by key or by model, with what is left of each limit.
- A first screen that explains the app and starts with a folder, Pictures, Downloads or a practice review with sample photos, and a view of what is being found while the first folder is scanned.
- **Check for New Files** in the File menu looks through every folder you added.
- **Move to Cleanup…** on each cleanup suggestion on Home, with a preview of every file before anything moves.
- Find (⌘F), a Go menu, and **Save as a Search** in the Edit menu. An empty search says where it looked and offers to look everywhere.
- Similar shots can be settled during review: keep the best and mark the rest in one step.
- `keepwise help`, and `keepwise export file.csv` for a spreadsheet.

### Changed
- The app now says plainly that Google may use what is sent with a free Gemini key to improve its products, and that people there may see it: in the setup guide, in Settings and before every send.
- A new Gemini key is checked with Google before it is saved, like a Claude key.
- Adding an empty folder says so, instead of "No new files".
- **Library details**, **File details** and other fold-outs open from anywhere on their title, not only the small arrow.
- When files are left out of a move, the reasons are full sentences, with the file name first.
- Photos fill the whole row at every thumbnail size.
- Restoring a safety copy can restart Keepwise for you: **Restart and Restore**.
- “Keepwise noticed…” makes one suggestion when two rules point at the same files.
- The two limits in Advanced sorting can no longer contradict each other.
- A scan you stopped offers **Continue**, and the question when you quit during work says what is kept.
- Large libraries open much faster. Counts, lists and Home are answered from one index, and coming back to Home is immediate.
- **To Review** counts the files that need a decision, not every file.
- Suggestions Keepwise isn't sure about are called "Needs a look". "Decide Later" is only ever your own choice.
- Questions appear on the window they belong to instead of stopping the whole app.
- The toolbar fits the smallest window, and the chosen text size reaches every label.
- Photo on Top is chosen from the right-click menu in Similar Shots.
- One main window, so the same library is never open twice.
- Sharing a video or document offers the original file instead of “0 ready to share”.
- Exporting a list as a spreadsheet gives plain column names, file names and dates, opens correctly in Excel and Numbers, and shows the file in Finder.

### Fixed
- Moving a whole list leaves out files Keepwise suggests keeping.
- Each choice is its own Undo step, and a file whose choice you take back returns to its place in To Review.
- Undo in Review also takes back a comparison made from there.
- A folder's count now matches To Review, and “Keep the Rest and Mark Reviewed” keeps every file still to review there (except cleanup suggestions), with one Undo for both.
- Files you chose to keep no longer count in cleanup suggestions such as “Not the best shot”.
- Continue Review carries on from the top when it reaches the end of the list.
- Videos macOS can't play (MKV, WMV, WebM and others) say so and offer to open in another app, instead of a blank tile and a warning that could never be cleared.
- The K and J keys work on videos in Review; macOS's player used to take them.
- Details gives the day of a trip for tickets; it used to show the date six months later when the ticket stops being worth keeping.
- The bar above a folder and its “mark reviewed” question count only the folders that are ticked.
- **Move to Cleanup Folder…** could open as an empty sheet that had to be escaped.
- White text on main buttons, tags, badges and ticks is readable in Dark Mode.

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

[Unreleased]: https://github.com/Divyansh-C13/keepwise/compare/v0.2.0...HEAD
[0.2.0]: https://github.com/Divyansh-C13/keepwise/compare/v0.1.0...v0.2.0
[0.1.0]: https://github.com/Divyansh-C13/keepwise/releases/tag/v0.1.0
