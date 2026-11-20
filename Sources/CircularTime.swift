import Foundation
import CoreGraphics

struct CircularTime {
    enum Handle { case start, end, range }
    static func wrap(_ value: Int) -> Int { (value % 1440 + 1440) % 1440 }
    static func minute(at point: CGPoint, center: CGPoint, step: Int = 5) -> Int {
        let angle = atan2(point.x-center.x, point.y-center.y)
        return wrap(Int((angle / (2 * .pi) * 1440 / Double(step)).rounded()) * step)
    }
    static func delta(from: Int, to: Int) -> Int { wrap(to-from+720)-720 }
    static func moved(start: Int, end: Int, handle: Handle, minute: Int, shift: Int = 0) -> (Int, Int) {
        switch handle {
        case .start: return (wrap(minute), end)
        case .end: return (start, wrap(minute))
        case .range: return (wrap(start+shift), wrap(end+shift))
        }
    }
}
