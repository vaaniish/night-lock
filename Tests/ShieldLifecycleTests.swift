import Foundation

@main
struct ShieldLifecycleTests {
    static func main() {
        let laptop = DisplayGeometry(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        let external = DisplayGeometry(id: 2, frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080))
        var state = ShieldLifecycle()
        precondition(state.reconcile(blocked: true, displays: [laptop]) == .enter)
        // Replay the presentation/screen-notification storm from the incident.
        // None of these calls may recreate windows or reset kiosk mode.
        for _ in 0..<10000 {
            precondition(state.reconcile(blocked: true, displays: [laptop]) == .unchanged)
        }
        precondition(state.reconcile(blocked: true, displays: [laptop, external]) == .layout)
        precondition(state.visible)
        precondition(state.reconcile(blocked: true, displays: [laptop, external]) == .unchanged)
        precondition(state.reconcile(blocked: true, displays: [external]) == .layout)
        precondition(state.reconcile(blocked: false, displays: [external]) == .leave)
        for _ in 0..<10000 {
            precondition(state.reconcile(blocked: false, displays: []) == .unchanged)
        }
        precondition(state.reconcile(blocked: true, displays: []) == .unchanged)
        precondition(state.reconcile(blocked: true, displays: [laptop]) == .enter)
        precondition(state.reconcile(blocked: true, displays: []) == .leave)
        print("PASS: notification storm preserves shield; physical display changes reconfigure once; exit is idempotent")
    }
}
