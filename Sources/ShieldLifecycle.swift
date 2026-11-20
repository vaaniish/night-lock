import Foundation
import CoreGraphics

struct DisplayGeometry: Equatable {
    let id: UInt32
    let frame: CGRect
}

/// Physical display geometry determines layout. Dock/menu visibility notifications
/// must not tear down an existing shield or change presentation options again.
struct ShieldLifecycle {
    enum Change: Equatable { case unchanged, enter, layout, leave }
    private(set) var displays: [DisplayGeometry] = []
    private(set) var visible = false

    mutating func reconcile(blocked: Bool, displays next: [DisplayGeometry]) -> Change {
        guard blocked && !next.isEmpty else {
            guard visible else { return .unchanged }
            visible = false
            displays = []
            return .leave
        }
        if !visible {
            visible = true
            displays = next
            return .enter
        }
        guard displays != next else { return .unchanged }
        displays = next
        return .layout
    }
}
