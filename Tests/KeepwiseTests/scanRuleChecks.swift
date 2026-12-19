import Foundation
import KeepwiseCore

/// The mint "not needed" signatures: what they catch, and what they must leave alone.
func scanRuleChecks() throws {
    func rec(_ path: String, unit: String? = nil, kind: MediaKind = .other, sensitive: Bool = false) -> MediaRecord {
        let u = URL(fileURLWithPath: path)
        var r = MediaRecord(file: u, kind: kind, digest: "x", size: 10)
        r.unit = unit
        if sensitive { r.sensitive = true }
        return r
    }
    let home = "/Volumes/Drive/Backups/server/home/alex"
    // Caught.
    check(ScanRules.check(rec(home + "/.bash_history", sensitive: true))?.allowPrivate == true)
    check(ScanRules.check(rec(home + "/.vscode-server", unit: "app_data", sensitive: true))?.allowPrivate == true)
    check(ScanRules.check(rec(home + "/.rustup", unit: "app_data")) != nil)
    check(ScanRules.check(rec(home + "/.oh-my-zsh", unit: "project")) != nil)
    check(ScanRules.check(rec(home + "/.selected_editor")) != nil)
    check(ScanRules.check(rec(home + "/.wdm", unit: "app_data")) != nil)
    check(ScanRules.check(rec(home + "/IDriveForLinux_2.25.02.zip", kind: .archive)) != nil)
    check(ScanRules.check(rec(home + "/snap/dbeaver/225/.config", unit: "app_data")) != nil)
    check(ScanRules.check(rec("/Volumes/Drive/PC/C/Users/x/Downloads/setup.exe", kind: .installer)) != nil)
    check(ScanRules.check(rec("/Volumes/Drive/PC/C/Users/x/AppData/Code/CachedData", unit: "cache")) != nil)
    // Left alone.
    check(ScanRules.check(rec(home + "/.ssh", unit: "app_data", sensitive: true)) == nil)
    check(ScanRules.check(rec(home + "/.config", unit: "app_data")) == nil)
    check(ScanRules.check(rec(home + "/Documents/notes.md", kind: .text)) == nil)
    check(ScanRules.check(rec(home + "/projects/app/.bash_history")) == nil)        // not directly in the home folder
    check(ScanRules.check(rec("/Volumes/Drive/photos/IMG_0001.jpg", kind: .photo)) == nil)
    check(ScanRules.check(rec(NSHomeDirectory() + "/.bash_history")) == nil)         // this Mac's own home
    check(!ScanRules.isMacRoot(NSTemporaryDirectory()))

    // Verdicts: a private history is "not needed" (still private); a private key folder stays kept.
    let hist = rec(home + "/.zsh_history", sensitive: true)
    check(Rules.onDevice(hist)?.0 == .junk)
    check(Rules.verdict(hist, config: AppConfig()).0 == .junk)
    let ssh = rec(home + "/.ssh", unit: "app_data", sensitive: true)
    check(Rules.verdict(ssh, config: AppConfig()).0 != .junk)
}
