# Keepwise MCP

Build the server with `swift build -c release --product keepwise-mcp`. Set your MCP client's stdio command to the absolute path of `.build/release/keepwise-mcp` in this checkout. Use the same library as the Mac app or set `KEEPWISE_DB` to another SQLite library.

## Start with read-only access

Add `--read-only` to the command arguments or set `KEEPWISE_MCP_READ_ONLY=1`. This mode only exposes 14 inspection tools. It opens the existing library read-only without migrating it or attaching the writable feature cache. Open the app first if a library needs creating or upgrading.

A client can still see sensitive catalog information such as names, paths, location and text. Only connect clients you trust. Local Only in Keepwise blocks its cloud services. It does not control where a separate MCP client sends the results it receives.

## Review a library

| Tool | Purpose |
| --- | --- |
| `review_summary` | See pending suggestions and recently added files, optionally under one folder. |
| `explain_suggestion` | Identify manual choices, local matches and AI suggestions for one path. |
| `compare_group` | Compare the indexed original and copies, or a group of similar shots. |
| `cleanup_plan` | Estimate eligible bytes and see why files would stay in place. |
| `recovery_status` | Find disconnected volumes or check which files in a move log can be restored. |
| `library_health` | Report missing files, errors and maintenance status. An optional SQLite quick check runs without repairs. |

Paged tools accept `limit` from 1 to 500 and a nonnegative `offset`. Pass `next_offset` back until it is absent. Repeat with the same sort and filters. If the library changes, restart pagination. Tools return JSON as text and also as structured content on protocol versions from 2025-06-18 onward.

## Changes and approvals

Omit the read-only flag only for a client that should change the library. Ask the user to approve actions before updating files, decisions or paid settings.

- `set_verdict` requires both `paths` and `verdict`. Explicit `null` clears a choice.
- `scan_folder` indexes the chosen folder locally. It may write a hidden folder marker and sync enabled drive journals. Geocoding requires the Mac setting and a separate approval.
- `analyze`, `ai_settings` with `test=true`, `scan_folder` with `geocode=true`, and `move_files` use previews. Send the request without confirmation, show the preview to the user, and get explicit approval. Then repeat the same arguments on the same connection with `confirm=true` and `token` set to the returned `dry_run_token` (`move_files` also accepts `dry_run_token`). Tokens are single-use (a mismatched confirmation also burns the token) and expire after ten minutes. Preview again if the request or selection changes. Setting `daily_budget_usd=0` in `ai_settings` requires `confirm_unlimited=true` even on preview.
- `export_csv` omits private, missing, moved and folder-unit records. Its default columns are type, decision and size. Explicit `redact=false` exports paths, names, GPS and other details. Existing outputs require `overwrite=true`.
- `undo_move` uses the `undo_log` returned by `move_files` (`null` when nothing was moved). Keep the log with its cleanup folder.

For progress, supply `_meta.progressToken` in `tools/call`. To stop queued or running work send `notifications/cancelled` with the original `requestId`. Cancellation is cooperative. A completed file move or network request cannot be cancelled retroactively. A cancelled `move_files` call still returns its result, including `undo_log`, so you can inspect or undo a partial move.

## Isolated verification

```sh
swift build --product keepwise-mcp
python3 scripts/test-mcp.py .build/debug/keepwise-mcp
```

The script uses a temporary home, library, synthetic files and cleanup folder. It checks approvals without sending anything to AI providers.
