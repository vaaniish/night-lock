import Foundation
import CoreGraphics

@main
struct CircularTimeTests {
    static func main() {
        let c = CGPoint.zero
        precondition(CircularTime.minute(at: CGPoint(x: 0, y: 100), center: c) == 0)
        precondition(CircularTime.minute(at: CGPoint(x: 100, y: 0), center: c) == 360)
        precondition(CircularTime.minute(at: CGPoint(x: 0, y: -100), center: c) == 720)
        precondition(CircularTime.minute(at: CGPoint(x: -100, y: 0), center: c) == 1080)
        precondition(CircularTime.delta(from: 1435, to: 5) == 10)
        precondition(CircularTime.delta(from: 5, to: 1435) == -10)
        let shifted = CircularTime.moved(start: 1380, end: 480, handle: .range, minute: 0, shift: 90)
        precondition(shifted.0 == 30 && shifted.1 == 570)
        precondition(CircularTime.wrap(shifted.1-shifted.0) == 540)
        let fine = CircularTime.moved(start: 1380, end: 480, handle: .start, minute: 1379)
        precondition(fine.0 == 1379 && fine.1 == 480)
        print("PASS: 24-hour dial geometry, midnight wrapping, independent handles and range duration")
    }
}
