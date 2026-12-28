// capsule-place — put the front window of an app at a place, through AX.
//
//   usage: place <app-name> <x> <y> [<w> <h>]
//   Coords are CG global points (origin top-left); a place on another display
//   can be negative. Without <w> <h> the window keeps its size.
//   exit: 0 the window reads back with that frame · 1 it does not, or there is
//   no such app or window · 2 usage
//
// Not `peekaboo window set-bounds`: peekaboo 4.11.1 first lists every running
// app, with a limit of its own, and in a guest on a loaded host it gave up
// ("Application inventory was unavailable while resolving 'TextEdit'",
// 2026-12-29); 3.9.4 reads a negative coordinate as another option.
//
// Compiled on the host each run and shipped over the share, like click.swift.

import AppKit
import ApplicationServices

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("capsule-place: \(message)\n".utf8))
    exit(code)
}

let args = CommandLine.arguments.dropFirst()
let numbers = args.dropFirst().compactMap(Double.init)
guard let name = args.first?.lowercased(), numbers.count == args.count - 1, [2, 4].contains(numbers.count) else {
    fail("usage: place <app-name> <x> <y> [<w> <h>]", 2)
}
var origin = CGPoint(x: numbers[0], y: numbers[1])
var size: CGSize? = numbers.count == 4 ? CGSize(width: numbers[2], height: numbers[3]) : nil

func read<T: BitwiseCopyable>(_ element: AXUIElement, _ name: String, _ type: AXValueType, _ zero: T) -> T? {
    var raw: AnyObject?, value = zero
    guard AXUIElementCopyAttributeValue(element, name as CFString, &raw) == .success, let raw,
          AXValueGetValue(raw as! AXValue, type, &value) else { return nil }
    return value
}

/// One try. An app that is still starting, or a guest that stalls, answers late.
func place() -> String? {
    guard let app = NSWorkspace.shared.runningApplications.first(where: {
        $0.localizedName?.lowercased() == name || $0.executableURL?.lastPathComponent.lowercased() == name
    }) else { return "no running app matches '\(name)'" }
    var windows: AnyObject?
    let error = AXUIElementCopyAttributeValue(
        AXUIElementCreateApplication(app.processIdentifier), kAXWindowsAttribute as CFString, &windows)
    guard let window = (windows as? [AXUIElement])?.first else { return "\(name) lists no window (AX error \(error.rawValue))" }
    // The size twice: a window is first cut to what fits at its old place.
    func resize() {
        if var size { AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &size)!) }
    }
    resize()
    AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &origin)!)
    resize()
    let at = read(window, kAXPositionAttribute, .cgPoint, CGPoint.zero)
    let now = read(window, kAXSizeAttribute, .cgSize, CGSize.zero)
    if at == origin, size == nil || now == size { return nil }
    return "the window is at \(at.map { "\($0.x),\($0.y)" } ?? "?") \(now.map { "\($0.width)x\($0.height)" } ?? "?")"
}

var problem = place()
for _ in 1..<10 where problem != nil {
    // Not a sleep: `runningApplications` stays as it was until the run loop runs.
    RunLoop.main.run(until: Date() + 0.5)
    problem = place()
}
if let problem { fail(problem) }
