// Types and clicks like a person, for the end-to-end test.
//   ci-press chord 40 17      hold ⌃⌥ and press the key codes one after the other
//   ci-press early 40 17      let go of ⌃⌥ before the second key
//   ci-press click 100 200    click at a screen position
import CoreGraphics
import Foundation

let a = CommandLine.arguments
let src = CGEventSource(stateID: .hidSystemState)
func key(_ k: CGKeyCode, _ down: Bool, _ f: CGEventFlags) {
    let e = CGEvent(keyboardEventSource: src, virtualKey: k, keyDown: down)!
    e.flags = f
    e.post(tap: .cghidEventTap)
    usleep(60_000)
}
if a[1] == "chord" {
    let both: CGEventFlags = [.maskControl, .maskAlternate]
    key(59, true, .maskControl); key(58, true, both)
    for k in a.dropFirst(2) { key(CGKeyCode(k)!, true, both); key(CGKeyCode(k)!, false, both); usleep(150_000) }
    key(58, false, .maskControl); key(59, false, [])
} else if a[1] == "early" {
    let both: CGEventFlags = [.maskControl, .maskAlternate], k = a.dropFirst(2).map { CGKeyCode($0)! }
    key(59, true, .maskControl); key(58, true, both)
    key(k[0], true, both); key(k[0], false, both)
    key(58, false, .maskControl); key(59, false, [])
    key(k[1], true, []); key(k[1], false, [])
} else {
    let p = CGPoint(x: Double(a[2])!, y: Double(a[3])!)
    for t in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: src, mouseType: t, mouseCursorPosition: p, mouseButton: .left)!.post(tap: .cghidEventTap)
        usleep(120_000)
    }
}
