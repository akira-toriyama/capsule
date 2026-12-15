// capsule-click — CGEvent click poster. peekaboo has --right but no
// middle-click, and wand's tome trigger IS middle-click, so the wand
// gate cannot be driven without this (upstream ask: helpers/UPSTREAM.md).
//
// usage: click <x> <y> [middle|right|left|move]
// Coords are CG GLOBAL (origin top-left, Y grows DOWN) — the same space
// wand's event tap reads from `CGEvent.location`.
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

let args = CommandLine.arguments
guard args.count >= 3,
      let x = Double(args[1]), let y = Double(args[2]) else {
    FileHandle.standardError.write(
        "usage: click <x> <y> [middle|right|left|move]\n".data(using: .utf8)!)
    exit(2)
}
let button = args.count > 3 ? args[3] : "middle"
let pt = CGPoint(x: x, y: y)
let src = CGEventSource(stateID: .hidSystemState)
let takeTimeout: UInt64 = 10_000_000_000   // ns; a starved guest took 0.33 s

func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

/// Post one event and return once the window server has taken it: its
/// per-type event counter moved past the value read before the post.
func post(_ type: CGEventType, _ mouseButton: CGMouseButton, _ number: Int64) {
    guard let e = CGEvent(mouseEventSource: src, mouseType: type,
                          mouseCursorPosition: pt, mouseButton: mouseButton)
    else {
        FileHandle.standardError.write("CGEvent create failed\n".data(using: .utf8)!)
        exit(3)
    }
    e.setIntegerValueField(.mouseEventButtonNumber, value: number)
    let before = CGEventSource.counterForEventType(.hidSystemState, eventType: type)
    e.post(tap: .cghidEventTap)
    let start = now()
    while CGEventSource.counterForEventType(.hidSystemState, eventType: type) == before {
        if now() - start > takeTimeout {
            FileHandle.standardError.write(
                "capsule-click: the window server did not take event type \(type.rawValue) within 10 s\n"
                    .data(using: .utf8)!)
            exit(4)
        }
        usleep(1_000)
    }
}

// Move first: wand anchors on the cursor position at button-down, and a
// bare down at a point the cursor never visited is not the flow we want
// to verify.
post(.mouseMoved, .left, 0)
usleep(120_000)

switch button {
case "middle":
    post(.otherMouseDown, .center, 2)
    usleep(40_000)
    post(.otherMouseUp, .center, 2)
case "right":
    post(.rightMouseDown, .right, 1)
    usleep(40_000)
    post(.rightMouseUp, .right, 1)
case "left":
    post(.leftMouseDown, .left, 0)
    usleep(40_000)
    post(.leftMouseUp, .left, 0)
case "move":
    break   // the move above is the whole action
default:
    FileHandle.standardError.write("unknown button \(button)\n".data(using: .utf8)!)
    exit(2)
}
