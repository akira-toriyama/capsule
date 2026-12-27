// capsule-click — CGEvent click, drag, wheel and key poster. peekaboo has no
// middle-click, and its drag is the left button only. wand opens its tome
// on a middle-click and draws a cast with a right-button drag, so the wand
// gates cannot be driven without this (upstream ask: helpers/UPSTREAM.md).
//
// usage: click <x> <y> [middle|right|left|move]
//        click drag <middle|right|left> <x,y>… [hold=<seconds>]
//        click wheel <x> <y> <lines>
//        click key <virtual-key-code> [cmd]
// Coords are CG GLOBAL (origin top-left, Y grows DOWN) — the same space
// wand's event tap reads from `CGEvent.location`.
//
// drag — press at the first point, move through the others in 8 pt steps
// (about 700 pt/s on an idle guest), stay on the last one for <seconds>
// (0.04 without `hold`), release there. One point is a click that is held.
// It prints one line per phase, `<epoch seconds> down|turn|hold|up`, each at
// the time the window server took that event (`turn`: every point between the
// first and the last): the marks that `capsule-watch film` picks its frames by.
//
// wheel — scroll the window under the point by <lines>: a positive number
// moves toward the end of the content.
//
// key — press and release one key, as a USB code would arrive (53 is Esc, 13
// is W). With `cmd`, Command goes down before it and comes up after it.
// `peekaboo hotkey` leaves Command down in the window server's state, and
// the next click is then a ⌘click (measured 2026-12-22, peekaboo 3.9.4).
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
        usage: click <x> <y> [middle|right|left|move]
               click drag <middle|right|left> <x,y>… [hold=<seconds>]
               click wheel <x> <y> <lines>
               click key <virtual-key-code> [cmd]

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

func post(_ type: CGEventType, _ button: Button?, at pt: CGPoint) {
    let e = CGEvent(mouseEventSource: src, mouseType: type,
                    mouseCursorPosition: pt, mouseButton: button?.cg ?? .left)
    e?.setIntegerValueField(.mouseEventButtonNumber, value: button?.number ?? 0)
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
func moveTo(_ pt: CGPoint) {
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
    guard let button = Button(name) else { usage("unknown button \(name)") }
    moveTo(pt)
    post(button.down, button, at: pt)
    usleep(40_000)
    post(button.up, button, at: pt)
}

func drag(_ args: [String]) {
    guard let name = args.first, let button = Button(name) else {
        usage("a drag needs a button: middle, right or left")
    }
    var hold = 0.04
    var points: [CGPoint] = []
    for arg in args.dropFirst() {
        if arg.hasPrefix("hold="), let s = Double(arg.dropFirst(5)), s >= 0 {
            hold = s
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

    moveTo(at)
    post(button.down, button, at: at)
    mark("down")
    usleep(40_000)
    for (i, corner) in points.enumerated().dropFirst() {
        if i > 1 { mark("turn") }
        let from = at
        let steps = max(1, Int((hypot(corner.x - from.x, corner.y - from.y) / 8).rounded(.up)))
        for step in 1...steps {
            let t = Double(step) / Double(steps)
            at = CGPoint(x: from.x + (corner.x - from.x) * t, y: from.y + (corner.y - from.y) * t)
            post(button.dragged, button, at: at)
            usleep(8_000)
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

func key(_ args: [String]) {
    guard let code = args.first.flatMap(CGKeyCode.init), args.count == 1 || args[1...] == ["cmd"]
    else { usage("a key needs <virtual-key-code> [cmd]") }
    let command: CGKeyCode = 55
    let flags: CGEventFlags = args.count == 2 ? .maskCommand : []
    func send(_ code: CGKeyCode, down: Bool, _ flags: CGEventFlags) {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
        e?.flags = flags
        post(e)
        usleep(40_000)
    }
    if !flags.isEmpty { send(command, down: true, flags) }
    send(code, down: true, flags)
    send(code, down: false, flags)
    if !flags.isEmpty { send(command, down: false, []) }
}

let args = Array(CommandLine.arguments.dropFirst())
let rest = Array(args.dropFirst())
switch args.first {
case "drag": drag(rest)
case "wheel": wheel(rest)
case "key": key(rest)
default: click(args)
}
