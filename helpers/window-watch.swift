// capsule-watch — what one process draws, and where its window is, many
// times a second. An ssh round trip per look is far too slow for either:
// halo's focus flash lasts 167 ms, and a drag moves a window every few ms.
//
//   usage: capsule-watch pixels <pid> <seconds> <x,y>…
//          capsule-watch frames <pid> <target-pid> <seconds>
//
// pixels — record the display with ONLY the windows of <pid> on it, on
//   black, so what other apps show never reaches a sample. One line per
//   frame in which a sample changed (up to 60 frames a second):
//     <epoch seconds> <RRGGBB of point 1> <RRGGBB of point 2> …
//   Points are CG GLOBAL points (origin top-left), as in capsule-ax-dump.
//   Over black, a translucent pixel reads as its colour times its alpha.
// frames — poll the window list and print a line whenever a frame changed:
//     <epoch seconds> <x y w h of <target-pid>'s front layer-0 window>
//                     <x y w h of <pid>'s front window, any layer>
//   A side with no window on screen prints `- - - -`.
//
// Both print `ready` once they are looking and `end <lines>` when <seconds>
// are over, so a reader can tell a quiet run from one that died. Times are
// wall-clock, the clock of the family's log lines.
//
//   exit: 0 done · 1 no such window / capture refused · 2 usage

import AppKit
import CoreMedia
import ScreenCaptureKit

func die(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data("capsule-watch: \(message)\n".utf8))
    exit(code)
}

let args = CommandLine.arguments
guard args.count >= 5, let pid = pid_t(args[2]) else {
    die(2, "usage: capsule-watch pixels <pid> <seconds> <x,y>… | frames <pid> <target-pid> <seconds>")
}
setvbuf(stdout, nil, _IOLBF, 0)

/// Wall-clock time of a host-clock stamp (`CMClockGetHostTimeClock`).
let wallOffset = Date().timeIntervalSince1970 - CMClockGetTime(CMClockGetHostTimeClock()).seconds
func stamp(_ hostSeconds: Double) -> String { String(format: "%.3f", hostSeconds + wallOffset) }

// MARK: - pixels

final class Sampler: NSObject, SCStreamOutput, SCStreamDelegate {
    let points: [(x: Int, y: Int)]
    var printed = 0
    private var last = ""

    init(points: [(x: Int, y: Int)]) { self.points = points }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        // Only .complete frames carry an image. They also come when another
        // app draws, so a frame by itself does not mean that <pid> repainted.
        guard type == .screen,
              let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let image = buffer.imageBuffer
        else { return }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image)?.assumingMemoryBound(to: UInt8.self)
        else { return }
        let row = CVPixelBufferGetBytesPerRow(image)
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        var line = ""
        for p in points {
            guard p.x >= 0, p.y >= 0, p.x < width, p.y < height else { line += " ------"; continue }
            let px = base + p.y * row + p.x * 4   // BGRA
            line += String(format: " %02X%02X%02X", px[2], px[1], px[0])
        }
        guard line != last else { return }
        print(stamp(buffer.presentationTimeStamp.seconds) + line)
        last = line
        printed += 1
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        die(1, "the capture stopped: \(error.localizedDescription)")
    }
}

func watchPixels(seconds: Double, points: [(x: Int, y: Int)]) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let app = content.applications.first(where: { $0.processID == pid }),
          let display = content.displays.first else { die(1, "pid \(pid) has no window to capture") }
    // By application, not by window: a window that the app hides, shows
    // again or creates during the recording stays part of it.
    let filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
    let config = SCStreamConfiguration()
    config.width = display.width      // one pixel per point
    config.height = display.height
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.colorSpaceName = CGColorSpace.sRGB
    config.backgroundColor = .black
    config.showsCursor = false
    config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    config.queueDepth = 8
    let sampler = Sampler(points: points)
    let queue = DispatchQueue(label: "capsule-watch")
    let stream = SCStream(filter: filter, configuration: config, delegate: sampler)
    try stream.addStreamOutput(sampler, type: .screen, sampleHandlerQueue: queue)
    try await stream.startCapture()
    print("ready")
    try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    try await stream.stopCapture()
    queue.sync { print("end \(sampler.printed)") }
}

// MARK: - frames

func watchFrames(target: pid_t, seconds: Double) {
    func rect(_ row: [String: Any]?) -> String {
        guard let b = row?[kCGWindowBounds as String] as? [String: Double],
              let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"]
        else { return "- - - -" }
        return String(format: "%.0f %.0f %.0f %.0f", x, y, w, h)
    }
    let clock = CMClockGetHostTimeClock()
    let end = CMClockGetTime(clock).seconds + seconds
    var last = "", printed = 0
    print("ready")
    while true {
        let now = CMClockGetTime(clock).seconds
        guard now < end else { break }
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                              kCGNullWindowID) as? [[String: Any]] ?? []
        func front(_ owner: pid_t, normalOnly: Bool) -> [String: Any]? {
            rows.first {
                $0[kCGWindowOwnerPID as String] as? pid_t == owner
                    && (!normalOnly || $0[kCGWindowLayer as String] as? Int == 0)
            }
        }
        let line = rect(front(target, normalOnly: true)) + " " + rect(front(pid, normalOnly: false))
        if line != last {
            print(stamp(now), line)
            last = line
            printed += 1
        }
        usleep(1_000)
    }
    print("end \(printed)")
}

// MARK: - main

_ = NSApplication.shared   // the window-server connection ScreenCaptureKit needs

switch args[1] {
case "pixels":
    guard let seconds = Double(args[3]) else { die(2, "not a number of seconds: \(args[3])") }
    let points = args.dropFirst(4).map { arg -> (x: Int, y: Int) in
        let xy = arg.split(separator: ",").compactMap { Int($0) }
        guard xy.count == 2 else { die(2, "not a point: \(arg)") }
        return (xy[0], xy[1])
    }
    Task {
        do { try await watchPixels(seconds: seconds, points: points) }
        catch { die(1, "no capture: \(error.localizedDescription)") }
        exit(0)
    }
    RunLoop.main.run()
case "frames":
    guard let target = pid_t(args[3]), let seconds = Double(args[4]) else {
        die(2, "frames takes a pid and a number of seconds")
    }
    watchFrames(target: target, seconds: seconds)
default:
    die(2, "unknown mode: \(args[1])")
}
