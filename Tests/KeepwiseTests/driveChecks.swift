import Foundation
import KeepwiseCore

func driveChecks() throws {
    check(DriveRecovery.volume("/Volumes/Family Photos/Trip/a.jpg") == "/Volumes/Family Photos")
    check(DriveRecovery.volume("/Users/me/Volumes/Trip") == nil)
    check(DriveRecovery.volume("/Volumes/") == nil)
    try withScratchFolder { root in
        let db = try Database(url: root.appendingPathComponent("db"))
        do {
            _ = try DriveRecovery.reconnect("/Volumes/" + UUID().uuidString, db: db)
            fatalError("Accepted an offline volume")
        } catch is DBError {}
    }
}
