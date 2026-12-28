// capsule-click — CGEvent click, drag, wheel and key poster: every click, drag
// and key that a driver sends from inside the guest. Why it is not peekaboo:
// helpers/UPSTREAM.md.
//
// usage: click <x> <y> [middle|right|left|double|move]
//        click drag <middle|right|left> <x,y>… [over=<seconds>] [hold=<seconds>]
//        click wheel <x> <y> <lines>
//        click key <virtual-key-code> [cmd]
//        click type <text>
// Coords are CG GLOBAL (origin top-left, Y grows DOWN) — the same space
// wand's event tap reads from `CGEvent.location`.
//
// double — two clicks of the left button, the second one as the second of a
// double-click.
//
// drag — press at the first point, move through the others in 8 pt steps
// (about 700 pt/s on an idle guest), stay on the last one for `hold` seconds
// (0.04 without it), release there. One point is a click that is held. With
// `over`, the way from the first point to the last takes at least that many
// seconds, in 60 steps: for a gate that reads the app while the drag runs.
// It prints one line per phase, `<epoch seconds> down|turn|hold|up`, each at
// the time the window server took that event (`turn`: every point between the
// first and the last): the marks that `capsule-watch film` picks its frames by.
//
// wheel — scroll the window under the point by <lines>: a positive number
// moves toward the end of the content.
//
// key — press and release one key, as a USB code would arrive (53 is Esc, 13
// is W). With `cmd`, Command goes down before it and comes up after it.
// `peekaboo hotkey` left Command down in the window server's state, and
// the next click was then a ⌘click (measured 2026-12-22, peekaboo 3.9.4).
//
// type — the keys of <text> on a US keyboard, one after the other: the letters
// a to z, with Shift for the capitals.
//
// Every event is posted, then WAITED FOR: the helper does not go on (or
// exit) until the window server has taken it. The window server checks a
// synthetic event's sender with tccd only when it processes the event; if
// the sender has exited by then, tccd cannot resolve it ("No such process"),
// SkyLight logs `Sender is prohibited from synthesizing events` and the event
// is dropped. On a starved guest that took 160-330 ms, and a helper that
// exited 40 ms after its down lost the click (docs/design.md, "A synthetic
// event needs its sender alive"). Exit 4: the window server never took an
// event within the timeout.

import CoreGraphics
import Foundation

func usage(_ problem: String) -> Never {
    FileHandle.standardError.write("""
        capsule-click: \(problem)
        usage: click <x> <y> [middle|right|left|double|move]
               click drag <middle|right|left> <x,y>… [over=<seconds>] [hold=<seconds>]
               click wheel <x> <y> <lines>
               click key <virtual-key-code> [cmd]
               click type <text>

        """.data(using: .utf8)!)
    exit(2)
}

struct Button {
    let cg: CGMouseButton, number: Int64
    let down: CGEventType, dragged: CGEventType, up: CGEventType

    init?(_ name: String) {
        switch name {
        case "middle":
            (cg, number) = (.center, 2)
            (down, dragged, up) = (.otherMouseDown, .otherMouseDragged, .otherMouseUp)
        case "right":
            (cg, number) = (.right, 1)
            (down, dragged, up) = (.rightMouseDown, .rightMouseDragged, .rightMouseUp)
        case "left":
            (cg, number) = (.left, 0)
            (down, dragged, up) = (.leftMouseDown, .leftMouseDragged, .leftMouseUp)
        default:
            return nil
        }
    }
}

let src = CGEventSource(stateID: .hidSystemState)
let takeTimeout = 10.0   // s; a starved guest took 0.33 s

func post(_ type: CGEventType, _ button: Button?, at pt: CGPoint, clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: src, mouseType: type,
                    mouseCursorPosition: pt, mouseButton: button?.cg ?? .left)
    e?.setIntegerValueField(.mouseEventButtonNumber, value: button?.number ?? 0)
    if clicks > 1 { e?.setIntegerValueField(.mouseEventClickState, value: clicks) }
    post(e)
}

/// Every event of this process passes here once the window server has taken it.
/// The tap is at the head of all of them, so an app that swallows an event does it
/// later. The counters of `CGEventSource` say it too, but macOS 27 refreshes them
/// only about every 0.5 s (docs/design.md, the same section).
let taken = DispatchSemaphore(value: 0)
let mine = Int64(getpid())
var tap: CFMachPort?
func listen() {
    tap = CGEvent.tapCreate(
        tap: .cghidEventTap, place: .headInsertEventTap, options: .listenOnly,
        eventsOfInterest: ~0,
        callback: { _, type, event, _ in
            if type == .tapDisabledByTimeout, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            if event.getIntegerValueField(.eventSourceUserData) == mine { taken.signal() }
            return Unmanaged.passUnretained(event)
        }, userInfo: nil)
    guard let tap else {
        FileHandle.standardError.write("capsule-click: no event tap: is the Accessibility grant there?\n".data(using: .utf8)!)
        exit(3)
    }
    Thread.detachNewThread {
        CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        CFRunLoopRun()
    }
}

/// Post one event and return once the window server has taken it.
func post(_ event: CGEvent?) {
    guard let e = event else {
        FileHandle.standardError.write("CGEvent create failed\n".data(using: .utf8)!)
        exit(3)
    }
    if tap == nil { listen() }
    e.setIntegerValueField(.eventSourceUserData, value: mine)
    e.post(tap: .cghidEventTap)
    guard taken.wait(timeout: .now() + takeTimeout) == .success else {
        FileHandle.standardError.write(
            "capsule-click: the window server did not take event type \(e.type.rawValue) within 10 s\n"
                .data(using: .utf8)!)
        exit(4)
    }
}

// Move first: wand anchors on the cursor position at button-down, and a
// bare down at a point the cursor never visited is not the flow we want
// to verify.
//
// The first event stays where the pointer is. A typed key hides the cursor
// until the mouse moves, and SwiftUI on macOS 27 gives an app no hover
// meanwhile. The window server shows the cursor again when the first move after
// the key goes nowhere. After one that goes elsewhere, no event that was tried
// showed it (docs/design.md, "A typed key hides the cursor").
func moveTo(_ pt: CGPoint) {
    post(.mouseMoved, nil, at: CGEvent(source: nil)?.location ?? pt)
    post(.mouseMoved, nil, at: pt)
    usleep(120_000)
}

func click(_ args: [String]) {
    guard args.count >= 2, let x = Double(args[0]), let y = Double(args[1]) else {
        usage("a click needs <x> <y>")
    }
    let name = args.count > 2 ? args[2] : "middle"
    let pt = CGPoint(x: x, y: y)
    if name == "move" { return moveTo(pt) }
    guard let button = Button(name == "double" ? "left" : name) else { usage("unknown button \(name)") }
    moveTo(pt)
    for n in 1...(name == "double" ? 2 : 1) {
        if n > 1 { usleep(40_000) }
        post(button.down, button, at: pt, clicks: Int64(n))
        usleep(40_000)
        post(button.up, button, at: pt, clicks: Int64(n))
    }
}

func drag(_ args: [String]) {
    guard let name = args.first, let button = Button(name) else {
        usage("a drag needs a button: middle, right or left")
    }
    var hold = 0.04
    var over: Double?
    var points: [CGPoint] = []
    for arg in args.dropFirst() {
        if arg.hasPrefix("hold="), let s = Double(arg.dropFirst(5)), s >= 0 {
            hold = s
            continue
        }
        if arg.hasPrefix("over="), let s = Double(arg.dropFirst(5)), s > 0 {
            over = s
            continue
        }
        let xy = arg.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        guard xy.count == 2, let x = xy[0], let y = xy[1] else { usage("not a point: \(arg)") }
        points.append(CGPoint(x: x, y: y))
    }
    guard var at = points.first else { usage("a drag needs a point") }
    func mark(_ phase: String) {
        print(String(format: "%.3f %@", Date().timeIntervalSince1970, phase))
        fflush(stdout)
    }

    func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }
    let whole = max(1, zip(points, points.dropFirst()).map(distance).reduce(0, +))
    let pause = over.map { UInt32($0 / 60 * 1_000_000) } ?? 8_000

    moveTo(at)
    post(button.down, button, at: at)
    mark("down")
    usleep(40_000)
    for (i, corner) in points.enumerated().dropFirst() {
        if i > 1 { mark("turn") }
        let from = at
        let length = distance(from, corner)
        let steps = max(1, Int((over == nil ? length / 8 : 60 * length / whole).rounded(.up)))
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            at = CGPoint(x: from.x + (corner.x - from.x) * t, y: from.y + (corner.y - from.y) * t)
            post(button.dragged, button, at: at)
            // Between the events and not by the clock: a guest that stalls would get
            // the late ones in one burst, and a window jump instead of a move.
            usleep(pause)
        }
    }
    mark("hold")
    usleep(UInt32(hold * 1_000_000))
    post(button.up, button, at: at)
    mark("up")
}

func wheel(_ args: [String]) {
    guard args.count == 3, let x = Double(args[0]), let y = Double(args[1]),
          let lines = Int32(args[2]) else { usage("a wheel needs <x> <y> <lines>") }
    moveTo(CGPoint(x: x, y: y))
    for _ in 0..<abs(lines) {
        // The wheel's own sign is the other way around: positive scrolls back.
        post(CGEvent(scrollWheelEvent2Source: src, units: .line, wheelCount: 1,
                     wheel1: lines > 0 ? -1 : 1, wheel2: 0, wheel3: 0))
        usleep(20_000)
    }
}

/// One key, with a modifier's key held around it.
func press(_ code: CGKeyCode, with modifier: (key: CGKeyCode, flag: CGEventFlags)? = nil) {
    func send(_ code: CGKeyCode, down: Bool, _ flags: CGEventFlags) {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
        e?.flags = flags
        post(e)
        usleep(40_000)
    }
    let flags = modifier?.flag ?? []
    if let modifier { send(modifier.key, down: true, flags) }
    send(code, down: true, flags)
    send(code, down: false, flags)
    if let modifier { send(modifier.key, down: false, []) }
}

func key(_ args: [String]) {
    guard let code = args.first.flatMap(CGKeyCode.init), args.count == 1 || args[1...] == ["cmd"]
    else { usage("a key needs <virtual-key-code> [cmd]") }
    press(code, with: args.count == 2 ? (55, .maskCommand) : nil)
}

func type(_ args: [String]) {
    // The virtual key codes of a to z (kVK_ANSI_A … kVK_ANSI_Z).
    let codes: [CGKeyCode] = [0, 11, 8, 2, 14, 3, 5, 4, 34, 38, 40, 37, 46, 45, 31, 35, 12, 15, 1, 17, 32, 9, 13, 7, 16, 6]
    guard args.count == 1, let text = args.first, !text.isEmpty,
          text.allSatisfy({ $0.isASCII && $0.isLetter }) else { usage("type needs one word of the letters a to z") }
    for letter in text {
        let code = codes[Int(letter.lowercased().utf8.first! - UInt8(ascii: "a"))]
        press(code, with: letter.isUppercase ? (56, .maskShift) : nil)
    }
}

let args = Array(CommandLine.arguments.dropFirst())
let rest = Array(args.dropFirst())
switch args.first {
case "drag": drag(rest)
case "wheel": wheel(rest)
case "key": key(rest)
case "type": type(rest)
default: click(args)
}
