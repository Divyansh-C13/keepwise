import Foundation
import KeepwiseCore

// MARK: tool definitions

func schema(_ props: [String: Any], required: [String] = []) -> [String: Any] {
    ["type": "object", "properties": props, "required": required, "additionalProperties": false]
}
let str: [String: Any] = ["type": "string", "minLength": 1]
let int: [String: Any] = ["type": "integer", "minimum": 1]
let bool: [String: Any] = ["type": "boolean"]
let strList: [String: Any] = ["type": "array", "minItems": 1, "maxItems": 500, "uniqueItems": true, "items": ["type": "string", "minLength": 1]]
let verdictEnum: [String: Any] = ["type": "string", "enum": Verdict.allCases.map(\.rawValue)]

let pageSize: Object = ["type": "integer", "minimum": 1, "maximum": 500]
let offset: Object = ["type": "integer", "minimum": 0, "maximum": 2147483647]
let tools: [[String: Any]] = [
    ["name": "library_stats", "description": "Counts for the Keepwise library: totals, file kinds (photo, video, document, spreadsheet, presentation, text, audio, archive, installer, other), verdicts (keep/review/junk/document/duplicate), WhatsApp, screenshots, GPS, top places, categories, cameras, people tags.",
     "inputSchema": schema([:])],
    ["name": "search_media", "description": "Full-text search over AI descriptions, titles, tags, OCR text, places, people tags, cameras and file names. Also searches document text. Optional filters (kind: photo, video, document, spreadsheet, presentation, text, audio, archive, installer, other; missing: file gone from disk; sensitive: secrets/others' personal data; doc_class e.g. aadhaar, bank_statement; unit: folder judged as one item, e.g. git, node_modules). sort: date (default), size, priority, relevance, name. Returns compact rows.",
     "inputSchema": schema(["query": str, "verdict": verdictEnum, "category": str, "whatsapp_only": bool, "videos_only": bool,
                            "kind": ["type": "string", "enum": MediaKind.allCases.map(\.rawValue)],
                            "folder": str, "limit": pageSize, "offset": offset, "missing": bool, "sensitive": bool, "doc_class": str, "unit": str,
                            "sort": ["type": "string", "enum": ["date", "size", "priority", "relevance", "name"]]])],
    ["name": "get_media", "description": "Everything known about one file: EXIF, GPS + place, Apple Vision results, WhatsApp/screenshot evidence, Gemini Decision probabilities, description, verdict.",
     "inputSchema": schema(["path": str], required: ["path"])],
    ["name": "scan_folder", "description": "Index a folder. Updates library records and may write a hidden .keepwise marker or sync enabled drive journals. No cloud AI. Place lookup is off by default. To send coordinates from this folder to Apple, enable it in Keepwise, preview with geocode=true, obtain explicit approval, then repeat with confirm=true and token=<dry_run_token>.",
     "inputSchema": schema(["folder": str, "geocode": bool, "confirm": bool, "token": str], required: ["folder"])],
    ["name": "analyze", "description": "Send scanned files to the configured AI provider (Gemini free tier, or Claude paid API) for verdicts and descriptions. Preview eligible files using paths OR limit (default 50). A preview or text can leave this Mac with filenames, dates, places, camera and names from Google Photos. Show the preview and get user approval for either provider before repeating the arguments with confirm=true and token=<dry_run_token>.",
     "inputSchema": schema(["paths": strList, "limit": pageSize, "describe": bool, "force": bool, "confirm": bool, "token": str])],
    ["name": "quota_status", "description": "Which AI provider is in use (Gemini or Claude). Gemini: today's per-account, per-model usage vs free-tier limits (resets midnight Pacific). Claude: model, effort, whether a key is in the Keychain, daily budget and US$ spent today and over 30 days.",
     "inputSchema": schema([:])],
    ["name": "ai_settings", "description": "Choose the AI provider for analyze (gemini or claude) and Claude's model, effort (low/medium/high) and daily budget in US$ (0 = no limit, requires confirm_unlimited=true). Returns the settings and the model list with prices. API keys are never set here: users enter keys in Keepwise Settings → AI Assistant.",
     "inputSchema": schema(["provider": ["type": "string", "enum": ["gemini", "claude"]],
                            "claude_model": ["type": "string", "enum": ClaudeModels.catalog.map(\.id)],
                            "effort": ["type": "string", "enum": ["low", "medium", "high"]],
                            "daily_budget_usd": ["type": "number", "minimum": 0],
                            "confirm_unlimited": bool, "confirm": bool, "token": str,
                            "test": ["type": "boolean", "description": "Send a paid test picture to Claude. Obtain explicit approval, then repeat with confirm=true and token=<dry_run_token>."]])],
    ["name": "set_verdict", "description": "Manually set (or clear with verdict=null) the verdict for files. Manual verdicts override AI.",
     "inputSchema": schema(["paths": strList, "verdict": ["type": ["string", "null"], "enum": Verdict.allCases.map(\.rawValue) as [Any] + [NSNull()]]], required: ["paths", "verdict"])],
    ["name": "export_csv", "description": "Write a CSV to a path. Excludes private, moved, missing files and folder units. By default only includes file type, verdict and size. Use redact=false only when paths, coordinates and names are explicitly requested. Refuses to overwrite an existing file unless overwrite=true.",
     "inputSchema": schema(["output_path": str, "verdict": verdictEnum, "overwrite": bool, "redact": bool], required: ["output_path"])],
    ["name": "move_files", "description": "Move files (or folder units) out of the library into a destination folder (never deletes; writes an undo log for this batch and returns its path, or null when nothing moved). Without confirm=true it returns a dry-run preview and a one-time dry_run_token. ALWAYS show the preview to the user and get their explicit OK before calling with confirm=true and token=<dry_run_token>. Protected or sensitive files are skipped and listed; include_protected=true only if the user explicitly agrees those can go too. Dangerous destinations (/, ~, ~/.Trash, /System, ~/Library…) are rejected.",
     "inputSchema": schema(["paths": strList, "verdict": verdictEnum, "destination": str, "confirm": bool, "token": str, "dry_run_token": str, "include_protected": bool], required: ["destination"])],
    ["name": "tag_media", "description": "Add or remove your own tags on files (e.g. family, keep, important). Tags listed in protection settings stop a photo being junked or moved without asking. Verdicts are re-checked immediately (no API calls).",
     "inputSchema": schema(["paths": strList, "add": strList, "remove": strList], required: ["paths"])],
    ["name": "folders", "description": "Every scanned folder with its file count, how many files are still to decide (review/junk/copies), whether you've marked it reviewed (and when), files new since then, and what the user said it is for (type, about, ai_off). Work folder by folder: finish one, mark it reviewed, move to the next.",
     "inputSchema": schema(["under": str, "only_unreviewed": bool, "limit": pageSize, "offset": offset])],
    ["name": "mark_folder_reviewed", "description": "Mark a folder and all its subfolders as reviewed (reviewed=true, the default) or take the mark off (false). keep_rest=true also keeps every file there that is still to review, except those suggested for cleanup. Never moves files.",
     "inputSchema": schema(["folder": str, "reviewed": bool, "keep_rest": bool], required: ["folder"])],
    ["name": "describe_folder", "description": "Record what a folder is for, as the user told you: type personal, project, samples, papers or downloads (null clears it), their own words (about), and ai_off=true to never send its files to an AI provider. Covers every folder inside unless one has its own type. In project, samples and papers folders nothing is suggested for cleanup; everything but personal stays out of family photos and people. Fields left out keep their value. Verdicts are re-checked (no API calls). Never guess the type yourself: ask the user.",
     "inputSchema": schema(["folder": str, "type": ["type": ["string", "null"], "enum": FolderPurpose.allCases.map(\.rawValue) as [Any] + [NSNull()]], "about": str, "ai_off": bool], required: ["folder"])],
    ["name": "list_people", "description": "Everyone in the library — named people and unnamed face groups (ArcFace recognition, on-device) — with id, aliases, core-family flag, closeness tier (core/close/familiar/acquaintance/stranger), closeness 0-1, photo count, protection policy and whether their photos are protected. Also protected tags and behaviour.",
     "inputSchema": schema(["include_unnamed": bool, "limit": pageSize, "offset": offset])],
    ["name": "person_graph", "description": "Who appears with a person (name, alias or #id): shared photos, photos standing right beside each other, and tie weight, strongest first.",
     "inputSchema": schema(["person": str, "limit": pageSize, "offset": offset], required: ["person"])],
    ["name": "update_person", "description": "Change a person (name, alias or #id): set core family, protection policy (auto = by closeness, always, never), rename (naming an unnamed group confirms its faces), add or remove an alias (e.g. Papa), merge into another person, or hide. Re-runs recognition, closeness and verdicts (free, on-device).",
     "inputSchema": schema(["person": str, "core": bool, "policy": ["type": "string", "enum": ["auto", "always", "never"]], "rename": str,
                            "add_alias": str, "remove_alias": str, "merge_into": str, "hidden": bool], required: ["person"])],
    ["name": "set_protection", "description": "Protect or unprotect people (their photos are never junked or moved without asking) and tags. ask_first=true sends would-be-junk protected photos to Review; false keeps them. Re-checks verdicts.",
     "inputSchema": schema(["protect_people": strList, "unprotect_people": strList, "protect_tags": strList, "unprotect_tags": strList, "ask_first": bool])],
    ["name": "name_face", "description": "Name a face (ids come from get_media's faces), or reject a suggested name with reject=true. Then re-runs face matching and verdict rules.",
     "inputSchema": schema(["face_id": int, "name": str, "reject": bool], required: ["face_id"])],
    ["name": "recheck_verdicts", "description": "Re-run face matching and the verdict rules (protection, blur, duplicates, thresholds) on stored data. Free, no API calls.",
     "inputSchema": schema([:])],
    ["name": "list_issues", "description": "Counts of files per problem (blurry, too dark, tiny, WhatsApp, forwarded, screenshot, screen recording, meme, accidental, exact copy, weaker similar shot, large video), with sample paths. Optional issue filter returns matching files.",
     "inputSchema": schema(["issue": ["type": "string", "enum": IssueKind.allCases.map(\.rawValue)], "limit": pageSize, "offset": offset])],
    ["name": "undo_move", "description": "Put files back where they were, using the undo log path move_files returned (keepwise-moves-*.jsonl, or an older keepwise-moves-*.json).",
     "inputSchema": schema(["log_path": str], required: ["log_path"])],
    ["name": "find_duplicates", "description": "Recompute exact (SHA-256) and near-duplicate (Apple Vision feature print) groups. threshold default 0.4 (lower = stricter).",
     "inputSchema": schema(["threshold": ["type": "number", "minimum": 0, "maximum": 2]])],
    ["name": "review_summary", "description": "How much review remains, new files and a short list of next decisions. Optional folder includes descendants.",
     "inputSchema": schema(["folder": str, "limit": pageSize, "offset": offset])],
    ["name": "explain_suggestion", "description": "Explain the stored choice, its source, issues and protection for one indexed path without requesting AI.",
     "inputSchema": schema(["path": str], required: ["path"])],
    ["name": "compare_group", "description": "Compare indexed exact copies or similar shots for a path. Includes the original even if it is in another folder. Does not verify disk contents.",
     "inputSchema": schema(["path": str, "kind": ["type": "string", "enum": ["exact", "similar"]], "limit": pageSize, "offset": offset], required: ["path"])],
    ["name": "cleanup_plan", "description": "Check a page of low-scoring junk or exact copies using move safeguards. Reports exclusions and bytes, creates no approval and moves nothing.",
     "inputSchema": schema(["folder": str, "kind": ["type": "string", "enum": ["junk", "duplicates"]], "limit": pageSize, "offset": offset])],
    ["name": "recovery_status", "description": "List missing or moved library items and disconnected drives. Optionally inspect a Keepwise move log. Does not restore files.",
     "inputSchema": schema(["log_path": str, "limit": pageSize, "offset": offset])],
    ["name": "library_health", "description": "Check library health, pending maintenance and missing, moved or failed items. Optional quick_check runs a SQLite consistency check without repairs.",
     "inputSchema": schema(["quick_check": bool])],
]

let inspectionTools: Set<String> = [
    "library_stats", "search_media", "get_media", "folders", "quota_status", "list_people", "person_graph",
    "list_issues", "review_summary", "explain_suggestion", "compare_group", "cleanup_plan", "recovery_status", "library_health"
]
let availableTools: [Object] = tools.compactMap { spec in
    guard let name = spec["name"] as? String else { return nil }
    let inspect = inspectionTools.contains(name)
    guard inspect || !readOnly else { return nil }
    var tool = spec
    tool["annotations"] = ["readOnlyHint": inspect, "destructiveHint": !inspect,
                           "openWorldHint": ["analyze", "scan_folder", "ai_settings"].contains(name)]
    return tool
}

func isJSONNumber(_ value: Any?) -> Bool {
    guard let n = value as? NSNumber else { return false }
    return CFGetTypeID(n) != CFBooleanGetTypeID() && n.doubleValue.isFinite
}

/// Validate the same restricted set of types and constraints advertised by tools/list.
/// Foundation bridges JSON booleans and numbers to NSNumber, so casts alone are insufficient.
func validationError(_ name: String, _ args: Object, schema: Object) -> String? {
    let properties = schema["properties"] as? Object ?? [:]
    for key in schema["required"] as? [String] ?? [] where args[key] == nil {
        return "\(key) is required." + (key == "verdict" ? " Use null to clear a manual choice." : "")
    }
    for (key, value) in args {
        guard let spec = properties[key] as? Object else { return "Unknown argument: \(key)." }
        let types = spec["type"] as? [String] ?? [spec["type"] as? String ?? ""]
        if value is NSNull && types.contains("null") { continue }
        func validString(_ s: String) -> Bool {
            !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !s.utf8.contains(0)
        }
        switch types.first {
        case "string":
            guard let s = value as? String, validString(s) else { return "\(key) must be a nonempty string." }
            if let choices = spec["enum"] as? [Any], !choices.contains(where: { $0 as? String == s }) {
                return "Invalid \(key). Accepted values: \(choices.compactMap { $0 as? String }.joined(separator: ", "))."
            }
        case "boolean":
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return "\(key) must be true or false." }
        case "integer", "number":
            guard isJSONNumber(value), let n = value as? NSNumber, types.first != "integer" || value is Int else {
                return "\(key) must be a valid \(types[0])."
            }
            if let min = spec["minimum"] as? Int, n.doubleValue < Double(min) { return "\(key) must be at least \(min)." }
            if let max = spec["maximum"] as? Int, n.doubleValue > Double(max) { return "\(key) cannot exceed \(max)." }
        case "array":
            guard let list = value as? [String], !list.isEmpty, list.count <= 500, list.allSatisfy(validString),
                  Set(list).count == list.count else { return "\(key) must contain 1 to 500 distinct nonempty strings." }
        default: return "Unsupported argument: \(key)."
        }
    }
    switch name {
    case "move_files":
        if args["paths"] == nil && args["verdict"] == nil && args["confirm"] as? Bool != true {
            return "Specify paths or a verdict to preview."
        }
        if args["token"] != nil && args["dry_run_token"] != nil { return "Provide one approval token." }
        if args["confirm"] as? Bool == true && args["token"] == nil && args["dry_run_token"] == nil {
            return "Confirming move_files requires token or dry_run_token from a preview."
        }
    case "ai_settings", "scan_folder":
        let network = name == "scan_folder" ? "geocode" : "test"
        if (args["confirm"] != nil || args["token"] != nil) && args[network] as? Bool != true {
            return "Confirmations require \(network)=true."
        }
        if args["confirm"] as? Bool == true && args["token"] == nil {
            return "Confirming \(name) requires token from a preview."
        }
        if name == "ai_settings", let budget = args["daily_budget_usd"] as? NSNumber, budget.doubleValue == 0,
           args["confirm_unlimited"] as? Bool != true {
            return "Setting daily_budget_usd to 0 disables the spending limit. Pass confirm_unlimited=true only after the user explicitly approves removing the cap."
        }
    case "analyze":
        if args["paths"] != nil && args["limit"] != nil { return "Choose paths or limit." }
        if args["confirm"] as? Bool == true && args["token"] == nil {
            return "Confirming analyze requires token from a preview."
        }
    case "name_face":
        if (args["name"] != nil) == (args["reject"] as? Bool == true) { return "Give a name or reject=true." }
    case "tag_media":
        if args["add"] == nil && args["remove"] == nil { return "Specify tags to add or remove." }
    case "update_person":
        if args.count == 1 { return "Specify a change to make." }
        if args["merge_into"] != nil && args.count > 2 { return "Merge separately from other person changes." }
    case "set_protection":
        if args.isEmpty { return "Specify a protection change." }
    case "describe_folder":
        if args.count == 1 { return "Say what the folder is for: type, about or ai_off." }
    case "mark_folder_reviewed":
        if args["reviewed"] as? Bool == false && args["keep_rest"] as? Bool == true { return "Cannot keep remaining files when unmarking a folder." }
    default: break
    }
    return nil
}
