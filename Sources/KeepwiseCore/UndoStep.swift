import Foundation

package extension UndoManager {
    /// Registers one change as one Undo step. Left to itself, the manager puts everything since the last mouse or key
    /// event into a single step, and choices are saved after a wait, so two of them could be undone together.
    func step(_ name: String, _ register: () -> Void) {
        let byEvent = groupsByEvent
        groupsByEvent = false
        beginUndoGrouping()
        register()
        setActionName(name)
        endUndoGrouping()
        groupsByEvent = byEvent
    }
}
