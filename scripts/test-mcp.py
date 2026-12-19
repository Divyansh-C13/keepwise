#!/usr/bin/env python3
"""Exercise the stdio server against a disposable library. No network requests or API keys."""
import json
import os
from pathlib import Path
import select
import sqlite3
import subprocess
import sys
import tempfile

BINARY = Path(sys.argv[1] if len(sys.argv) > 1 else ".build/debug/keepwise-mcp").resolve()


class Client:
    def __init__(self, home, db, *args, protocol="2099-01-01"):
        self.protocol = protocol
        env = dict(os.environ, HOME=str(home), CFFIXED_USER_HOME=str(home), KEEPWISE_DB=str(db))
        env.pop("KEEPWISE_MCP_READ_ONLY", None)
        self.proc = subprocess.Popen([str(BINARY), *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     env=env, cwd=home, bufsize=0)
        self.index = 0
        self.progress = []

    def __enter__(self):
        assert self.request("tools/list", {})["error"]["code"] == -32002
        init = self.request("initialize", {"protocolVersion": self.protocol, "capabilities": {},
                                           "clientInfo": {"name": "test", "version": "1"}})
        expected = "2025-11-25" if self.protocol == "2099-01-01" else self.protocol
        assert init["result"]["protocolVersion"] == expected
        self.send("notifications/initialized", {})
        return self

    def __exit__(self, *args):
        self.proc.stdin.close()
        assert self.proc.wait(timeout=15) == 0

    def send(self, method, params, request_id=None):
        obj = {"jsonrpc": "2.0", "method": method, "params": params}
        if request_id is not None:
            obj["id"] = request_id
        self.proc.stdin.write((json.dumps(obj) + "\n").encode())

    def receive(self, request_id):
        while True:
            assert select.select([self.proc.stdout], [], [], 30)[0], f"timeout waiting for {request_id}"
            msg = json.loads(self.proc.stdout.readline())
            if msg.get("method") == "notifications/progress":
                self.progress.append(msg["params"])
                continue
            assert msg["id"] == request_id, msg
            return msg

    def request(self, method, params):
        self.index += 1
        self.send(method, params, self.index)
        return self.receive(self.index)

    def call(self, name, args=None, *, error=False, progress=None):
        params = {"name": name, "arguments": args if args is not None else {}}
        if progress is not None:
            params["_meta"] = {"progressToken": progress}
        msg = self.request("tools/call", params)
        result = msg.get("result", {})
        if error:
            assert result.get("isError") or "error" in msg, msg
            return result
        assert not result.get("isError") and "structuredContent" in result, msg
        assert json.loads(result["content"][0]["text"]) == result["structuredContent"]
        return result["structuredContent"]


def check(root):
    db = root / "test.sqlite"
    folder = root / "input"
    folder.mkdir()
    names = ["alpha.txt", "beta.txt", "different.txt"]
    for i, name in enumerate(names):
        (folder / name).write_text("Garden trip on Friday\n" if i < 2 else "Weekend on the coast\n")
    unique = str(folder / names[-1])
    config_path = root / "Library/Application Support/Keepwise/config.json"
    with Client(root, db, "--read-only") as client:
        client.call("library_stats", error=True)
        client.call("scan_folder", {"folder": str(folder)}, error=True)
        assert not db.exists() and not config_path.parent.exists()

    with Client(root, db) as client:
        tools = {item["name"]: item for item in client.request("tools/list", {})["result"]["tools"]}
        assert "verdict" in tools["set_verdict"]["inputSchema"]["required"]
        assert tools["review_summary"]["annotations"]["readOnlyHint"]
        assert not tools["find_duplicates"]["annotations"]["readOnlyHint"]
        client.call("set_verdict", {"paths": [unique]}, error=True)
        client.call("search_media", {"limit": True}, error=True)
        client.call("search_media", {"limit": 501}, error=True)
        client.call("search_media", {"offset": -1}, error=True)
        client.call("search_media", {"sort": "typo"}, error=True)
        client.call("search_media", {"typo": True}, error=True)
        client.call("search_media", [], error=True)
        client.call("scan_folder", {"folder": str(folder), "geocode": 1}, error=True)
        client.call("move_files", {"destination": str(root / "aside"), "paths": [unique], "confirm": True}, error=True)
        client.call("analyze", {"paths": [unique], "confirm": True}, error=True)
        client.call("scan_folder", {"folder": str(folder), "geocode": True, "confirm": True}, error=True)
        client.call("ai_settings", {"test": True, "confirm": True}, error=True)
        unlimited_err = client.call("ai_settings", {"daily_budget_usd": 0, "test": True}, error=True)
        assert "dry_run_token" not in json.dumps(unlimited_err), unlimited_err
        client.send("tools/call", {"name": "scan_folder", "arguments": {"folder": str(folder)}})
        client.request("ping", {})
        assert not db.exists(), "Invalid arguments or a notification caused a write"

        scan = client.call("scan_folder", {"folder": str(folder)}, progress="scan")
        assert scan["total_files"] == 3 and not scan["place_lookup_enabled"], scan
        assert config_path.is_file(), "Settings did not use the isolated home directory"
        assert client.progress and all(p["progressToken"] == "scan" for p in client.progress)
        values = [p["progress"] for p in client.progress]
        assert values == sorted(set(values))
        assert client.call("library_stats")["total"] == 3
        assert client.call("library_health", {"quick_check": True})["quick_check"] == ["ok"]
        assert client.call("review_summary", {"folder": str(folder)})["totals"]["in_place"] == 3
        page = client.call("search_media", {"sort": "name", "limit": 2})
        assert page["count"] == 3 and page["next_offset"] == 2
        more = client.call("search_media", {"sort": "name", "offset": page["next_offset"], "limit": 2})
        assert len(more["results"]) == 1 and "next_offset" not in more
        assert {r["path"] for r in page["results"] + more["results"]} == {str(folder / n) for n in names}
        assert client.call("folders", {"limit": 1})["count"] == 1
        assert client.call("list_people")["count"] == 0
        client.call("list_issues")
        group = client.call("compare_group", {"path": str(folder / "alpha.txt")})
        assert group["count"] == 2 and group["kind"] == "exact", group
        plan = client.call("cleanup_plan", {"kind": "duplicates"})
        assert len(plan["eligible_paths"]) == 1 and plan["moved"] == 0, plan
        assert client.call("recovery_status")["count"] == 0
        client.call("get_media", {"path": str(folder / "unknown")}, error=True)
        private = root / "basic.csv"
        export = client.call("export_csv", {"output_path": str(private)})
        assert export["redacted"] and export["rows"] == 3 and export["excluded"] == 0
        assert str(folder) not in private.read_text() and "size_bytes" in private.read_text()
        client.call("export_csv", {"output_path": str(private), "redact": False}, error=True)
        assert str(folder) not in private.read_text()
        client.call("export_csv", {"output_path": str(private), "redact": False, "overwrite": True})
        assert unique in private.read_text()

        client.call("set_verdict", {"paths": [unique], "verdict": "keep"})
        for value in [42, True, [], "invalid"]:
            client.call("set_verdict", {"paths": [unique], "verdict": value}, error=True)
        client.call("set_verdict", {"paths": [unique]}, error=True)
        assert client.call("explain_suggestion", {"path": unique})["verdict"] == "keep"
        aside = root / "aside"
        move = {"destination": str(aside), "paths": [unique]}
        assert client.call("move_files", move)["would_move"] == 0
        assert client.call("set_verdict", {"paths": [unique], "verdict": None})["verdict"] is None
        assert not client.call("explain_suggestion", {"path": unique})["manual"]
        preview = client.call("move_files", move)
        assert preview["would_move"] == 1 and Path(unique).exists()
        confirm = dict(move, confirm=True, token=preview["dry_run_token"])
        client.call("set_verdict", {"paths": [unique], "verdict": "review"})
        stale = client.call("move_files", confirm)
        assert stale["moved"] == 0 and stale["skipped"] + stale["failed"] == 1 and Path(unique).exists(), stale
        assert stale["undo_log"] is None, stale
        assert not aside.exists(), "Stale move created destination directory or empty undo log"
        # Mismatched confirm attempt must burn the single-use token immediately.
        burned = client.call("move_files", move)
        assert burned["would_move"] == 1
        mismatched = {"destination": str(root / "other-aside"), "paths": [unique],
                      "confirm": True, "token": burned["dry_run_token"]}
        client.call("move_files", mismatched, error=True)
        client.call("move_files", dict(move, confirm=True, token=burned["dry_run_token"]), error=True)
        assert Path(unique).exists() and not aside.exists() and not (root / "other-aside").exists()
        preview = client.call("move_files", move)
        confirm = dict(move, confirm=True, token=preview["dry_run_token"])
        receipt = client.call("move_files", confirm)
        assert receipt["moved"] == 1 and not Path(unique).exists(), receipt
        client.call("move_files", confirm, error=True)
        log = {"log_path": receipt["undo_log"]}
        assert client.call("recovery_status", log)["restorable"] == 1
        assert client.call("undo_move", log)["restored"] == 1 and Path(unique).exists()

        # The token must be bound to options and provider. Never present a valid token for a live call.
        config = json.loads(config_path.read_text())
        config["accounts"] = []
        for provider in ("gemini", "claude"):
            config["aiProviderSetting"] = provider
            config_path.write_text(json.dumps(config))
            options = {"paths": [unique]}
            preview = client.call("analyze", options)
            assert preview["provider"] == provider and preview["confirmation_required"] and preview["sent"] == 0, preview
            client.call("analyze", dict(options, confirm=True), error=True)
            client.call("analyze", dict(options, describe=False, confirm=True, token=preview["dry_run_token"]), error=True)
        unlimited_err = client.call("ai_settings", {"daily_budget_usd": 0, "test": True}, error=True)
        assert "dry_run_token" not in json.dumps(unlimited_err), unlimited_err
        assert client.call("ai_settings", {"test": True})["confirmation_required"]
        client.call("ai_settings", {"test": True, "confirm": True}, error=True)
        config["lookupPlacesSetting"] = True
        config_path.write_text(json.dumps(config))
        preview = client.call("scan_folder", {"folder": str(folder), "geocode": True})
        assert preview["confirmation_required"] and preview["sent"] == 0
        client.call("scan_folder", {"folder": str(folder), "geocode": True, "confirm": True}, error=True)
        client.call("ai_settings", {"test": True, "confirm": True, "token": preview["dry_run_token"]}, error=True)
        scan = client.call("scan_folder", {"folder": str(folder)})
        assert not scan["place_lookup_enabled"] and scan["skipped_unchanged"] == 3
        config["localOnlySetting"] = True
        config_path.write_text(json.dumps(config))
        client.call("analyze", {"limit": 1}, error=True)
        client.call("ai_settings", {"test": True}, error=True)
        client.call("scan_folder", {"folder": str(folder), "geocode": True}, error=True)

        # Queue two writes behind a temporary SQLite lock. Ping confirms cancellation was processed.
        connection = sqlite3.connect(db)
        connection.execute("BEGIN IMMEDIATE")
        def verdict(choice):
            return {"name": "set_verdict", "arguments": {"paths": [unique], "verdict": choice}}
        client.send("tools/call", verdict("review"), "first")
        client.send("tools/call", verdict("junk"), "cancel-me")
        client.send("notifications/cancelled", {"requestId": "cancel-me"})
        client.request("ping", {})
        connection.rollback()
        connection.close()
        assert "result" in client.receive("first")
        assert client.call("explain_suggestion", {"path": unique})["verdict"] == "review"

    before = db.read_bytes(), config_path.read_bytes()
    with Client(root, db, "--read-only") as client:
        specs = client.request("tools/list", {})["result"]["tools"]
        assert all(tool["annotations"]["readOnlyHint"] for tool in specs)
        assert client.call("library_health")["read_only"]
        assert client.call("search_media")["count"] == 3
        client.call("set_verdict", {"paths": [unique], "verdict": "junk"}, error=True)
        client.call("export_csv", {"output_path": str(root / "never.csv")}, error=True)
        assert not (root / "never.csv").exists()
    with Client(root, db, "--read-only", protocol="2024-11-05") as legacy:
        reply = legacy.request("tools/call", {"name": "library_stats"})["result"]
        assert "structuredContent" not in reply and json.loads(reply["content"][0]["text"])["total"] == 3
    assert before == (db.read_bytes(), config_path.read_bytes())


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="keepwise-mcp-") as tmp:
        check(Path(tmp).resolve())
    print("Keepwise MCP checks passed")
