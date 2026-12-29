// capsule-watch — what one process draws, where its window is, and what the
// screen shows, many times a second. An ssh round trip per look is far too
// slow for any of them: halo's focus flash lasts 167 ms, a drag moves a
// window every few ms, and wand's fire burst is gone after 0.9 s.
//
//   usage: capsule-watch pixels <pid> <seconds> <x,y>…
//          capsule-watch frames <pid> <target-pid> <seconds>
//          capsule-watch film <seconds> <x,y,w,h> <prefix> <marks-file> [box=<x,y,w,h>] <mark>+<ms>…
//
// pixels — record the display with ONLY the windows of <pid> on it, on
//   black, so what other apps show never reaches a sample. One line per
//   frame in which a sample changed (up to 60 frames a second):
//     <epoch seconds> <RRGGBB of point 1> <RRGGBB of point 2> …
//   Points are CG GLOBAL points (origin top-left), as in capsule-ax-dump.
//   Over black, a translucent pixel reads as its colour times its alpha.
//   macOS sends the first frame once <pid> has a window on the screen, and that
//   frame prints a line. So `end 0` means that <pid> showed no window. A window
//   without a frame is an error: nothing was looked at. If <pid> has a window at
//   the start, <seconds> count from the first frame.
// frames — poll the window list and print a line whenever a frame changed:
//     <epoch seconds> <x y w h of <target-pid>'s front layer-0 window>
//                     <x y w h of <pid>'s front window, any layer>
//   A side with no window on screen prints `- - - -`.
// film — record a region of the display with everything on it but the
//   pointer, in the display's own pixels, up to 30 frames a second. While it
//   records, the caller appends lines `<epoch seconds> <mark>` to
//   <marks-file> (`capsule-click drag` prints them). For each pick, the frame
//   that was on screen <ms> after the first line of that mark goes to
//   <prefix>-<mark><ms>.png, with a line that names the file, its size in
//   pixels, the display's scale and the age of the frame. It ends after the
//   last pick; a pick that has not come within <seconds> is an error.
//
//   With box=<x,y,w,h>, in pixels of the film, it also looks for something that
//   comes there and leaves, and adds two marks: `drawn` is the first frame whose
//   box differs from the first frame of the film, and `bare` the first one
//   after that whose box does not. The film then lasts until `bare`. A pick may
//   be before it: `bare-400`. For each mark a line says when it was, in ms after
//   the mark `up`, and for how much of that time the guest was paused:
//     box drawn <ms> ms after up, the guest paused for <ms> ms of them
//   `box not drawn …` after `drawnWithin` and `box not bare …` after `bareWithin`
//   are answers, not errors, and the picks of a mark that never was get no file.
//
// All three print `ready` once they are looking and `end <lines>` at the end
// (pixels and frames: when <seconds> are over), so a reader can tell a quiet
// run from one that died. Times are wall-clock, the clock of the family's
// log lines.
//
//   exit: 0 done · 1 no such window / capture refused / no frame / no such pick · 2 usage

import AppKit
import CoreMedia
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

func die(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data("capsule-watch: \(message)\n".utf8))
    exit(code)
}

let args = CommandLine.arguments
guard args.count >= 5 else {
    die(2, "usage: capsule-watch pixels <pid> <seconds> <x,y>… | frames <pid> <target-pid> <seconds>"
        + " | film <seconds> <x,y,w,h> <prefix> <marks-file> [box=<x,y,w,h>] <mark>+<ms>…")
}
/// The process that `pixels` and `frames` look at.
func watchedPid() -> pid_t {
    guard let pid = pid_t(args[2]) else { die(2, "not a pid: \(args[2])") }
    return pid
}
setvbuf(stdout, nil, _IOLBF, 0)

/// Wall-clock time of a host-clock stamp (`CMClockGetHostTimeClock`).
let wallOffset = Date().timeIntervalSince1970 - CMClockGetTime(CMClockGetHostTimeClock()).seconds
func stamp(_ hostSeconds: Double) -> String { String(format: "%.3f", hostSeconds + wallOffset) }

// MARK: - streams

/// s that `pixels` waits for its first frame: five streams, the last for 5 s.
let firstWithin = 20.0

/// s after a frame was drawn. A screen that stands still sends no newer frame, so
/// the end waits this long for a late one. On a loaded host the latest came after
/// 0.49 s (t-asq0, 2026-12-29).
let deliveredWithin = 1.0

/// What to do when no stream sends anything, not even that nothing changed.
let noStream = ": macOS sends no capture stream anything in this clone, and a new stream does not help."
    + " `screencapture -x -R<x,y,w,h> <file>.png` still takes pictures there, with every app in them;"
    + " in a new clone a stream works again"

protocol Watcher: SCStreamOutput, SCStreamDelegate {
    /// Whether the stream sent anything: it says many times a second that nothing changed.
    var alive: Bool { get }
    /// Whether a frame came.
    var started: Bool { get }
}

/// A stream that has sent its first frame. On a loaded guest ScreenCaptureKit can
/// lose that one on its way here ("Video sample buffer missing
/// SCStreamUpdateFrameStatus attachment" in the log), and a screen that stands
/// still sends no other one. So a stream without a frame is replaced, each time
/// after twice the wait, since a slow one is not a lost one (t-xwxh, 2026-12-29).
/// Without a frame it comes back only when `due` says that none is to be expected.
func startStream(_ filter: SCContentFilter, _ config: SCStreamConfiguration, to watcher: some Watcher,
                 on queue: DispatchQueue, within seconds: Double,
                 due: () -> Bool = { true }) async throws -> SCStream {
    func start() async throws -> SCStream {
        let stream = SCStream(filter: filter, configuration: config, delegate: watcher)
        try stream.addStreamOutput(watcher, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        return stream
    }
    let limit = Date().timeIntervalSince1970 + seconds
    var stream = try await start()
    var patience = 1.0, replaceAt = Date().timeIntervalSince1970 + patience
    while !queue.sync(execute: { watcher.started }), due() {
        let now = Date().timeIntervalSince1970
        guard now < limit else {
            die(1, "no frame within \(seconds) s" + (queue.sync { watcher.alive } ? "" : noStream))
        }
        if now > replaceAt {
            try? await stream.stopCapture()
            stream = try await start()
            patience *= 2
            replaceAt = Date().timeIntervalSince1970 + patience
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    return stream
}

// MARK: - pixels

final class Sampler: NSObject, Watcher {
    let points: [(x: Int, y: Int)]
    var printed = 0
    private(set) var alive = false
    var started: Bool { printed > 0 }
    private var last = ""

    init(points: [(x: Int, y: Int)]) { self.points = points }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        alive = true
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

/// Whether <pid> has a window that shows on the display.
func shows(_ pid: pid_t, on display: CGRect) -> Bool {
    let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                          kCGNullWindowID) as? [[String: Any]] ?? []
    return rows.contains { row in
        guard row[kCGWindowOwnerPID as String] as? pid_t == pid, row[kCGWindowAlpha as String] as? Double != 0,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds) else { return false }
        return frame.intersects(display)
    }
}

func watchPixels(pid: pid_t, seconds: Double, points: [(x: Int, y: Int)]) async throws {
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
    // While <pid> has no window on the display, the stream sends nothing at all, as in
    // a clone that sends no stream anything. halo's ring is gone when its return is
    // recorded (macOS 27.3, 2026-12-29).
    var shown = false   // at any look, so also when the window has gone again
    func due() -> Bool {
        let now = shows(pid, on: display.frame)
        shown = shown || now
        return now
    }
    let stream = try await startStream(filter, config, to: sampler, on: queue, within: firstWithin, due: due)
    print("ready")
    let end = Date().timeIntervalSince1970 + seconds
    while case let left = end - Date().timeIntervalSince1970, left > 0 {
        if !shown, !queue.sync(execute: { sampler.started }) { shown = due() }
        try await Task.sleep(nanoseconds: UInt64(min(left, 0.05) * 1e9))
    }
    if shown, !queue.sync(execute: { sampler.started }) {
        try await Task.sleep(nanoseconds: UInt64(deliveredWithin * 1e9))
    }
    try await stream.stopCapture()
    queue.sync {
        guard sampler.started || !shown else {
            die(1, "no frame, though pid \(pid) had a window on the screen" + (sampler.alive ? "" : noStream))
        }
        print("end \(sampler.printed)")
    }
}

// MARK: - frames

func watchFrames(pid: pid_t, target: pid_t, seconds: Double) {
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

// MARK: - film

let drawnWithin = 5.0, bareWithin = 10.0   // s after `up` and after `drawn`

struct Pick {
    let mark: String, ms: Double
    init?(_ arg: String) {
        guard let sign = arg.lastIndex(where: { "+-".contains($0) }), sign != arg.startIndex,
              let ms = Double(arg[sign...]) else { return nil }
        (mark, self.ms) = (String(arg[..<sign]), ms)
        guard ms >= 0 || mark == "bare" else { return nil }   // the other marks end no film
    }
    var name: String { "\(mark)\(Int(ms))" }
}

/// When the guest was paused. A loaded host runs the guest's CPUs late, and every
/// process in it waits. A thread that only sleeps shows that: it wakes late.
final class Pauses: @unchecked Sendable {
    private let lock = NSLock()
    private var naps: [(start: Double, late: Double)] = []

    init() {
        let thread = Thread { [self] in
            while true {
                let start = Date().timeIntervalSince1970
                usleep(5_000)
                let late = Date().timeIntervalSince1970 - start - 0.005
                // An idle guest oversleeps by a few ms.
                if late > 0.02 { lock.withLock { naps.append((start, late)) } }
            }
        }
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func between(_ from: Double, _ to: Double) -> Double {
        lock.withLock { naps }.reduce(0) { sum, nap in
            sum + max(0, min(to, nap.start + nap.late) - max(from, nap.start))
        }
    }
}

/// The frames of a region, each kept only if it differs from the one before.
final class Reel: NSObject, Watcher {
    struct Frame { let time: Double, width: Int, height: Int, bgra: Data, boxDiffers: Bool }
    private(set) var frames: [Frame] = []
    /// When the newest frame was drawn, kept or not. Frames come in order, so every
    /// earlier one is here.
    private(set) var newest = 0.0
    private(set) var alive = false
    var started: Bool { !frames.isEmpty }
    private let box: CGRect?
    init(box: CGRect?) { self.box = box }

    /// Whether a channel of a pixel of the box is off by more than the noise of
    /// helpers/pixels.py.
    private func boxDiffers(_ bgra: Data, width: Int, height: Int) -> Bool {
        guard let box = box?.intersection(CGRect(x: 0, y: 0, width: width, height: height)),
              !box.isEmpty, let first = frames.first else { return false }
        return bgra.withUnsafeBytes { now in
            first.bgra.withUnsafeBytes { before in
                for y in Int(box.minY)..<Int(box.maxY) {
                    for x in Int(box.minX)..<Int(box.maxX) {
                        let at = (y * width + x) * 4
                        for channel in at..<(at + 3)
                        where abs(Int(now[channel]) - Int(before[channel])) > 16 { return true }
                    }
                }
                return false
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer,
                of type: SCStreamOutputType) {
        alive = true
        guard type == .screen,
              let info = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = info.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let image = buffer.imageBuffer
        else { return }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
        let row = CVPixelBufferGetBytesPerRow(image)
        var bgra = Data(capacity: width * height * 4)   // a copy: the stream reuses its buffers
        for y in 0..<height {
            bgra.append((base + y * row).assumingMemoryBound(to: UInt8.self), count: width * 4)
        }
        newest = buffer.presentationTimeStamp.seconds + wallOffset
        if let last = frames.last, last.bgra == bgra { return }
        frames.append(Frame(time: newest, width: width, height: height, bgra: bgra,
                            boxDiffers: boxDiffers(bgra, width: width, height: height)))
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        die(1, "the capture stopped: \(error.localizedDescription)")
    }
}

func writePNG(_ frame: Reel.Frame, scale: Double, to path: String) {
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue
    guard let provider = CGDataProvider(data: frame.bgra as CFData),
          let image = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8,
                              bitsPerPixel: 32, bytesPerRow: frame.width * 4,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                              decode: nil, shouldInterpolate: false, intent: .defaultIntent),
          let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                    UTType.png.identifier as CFString, 1, nil)
    else { die(1, "cannot write \(path)") }
    CGImageDestinationAddImage(out, image, [kCGImagePropertyDPIWidth: 72 * scale,
                                            kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary)
    guard CGImageDestinationFinalize(out) else { die(1, "cannot write \(path)") }
}

func film(seconds: Double, region: CGRect, prefix: String, marksPath: String,
          box: CGRect?, picks: [Pick]) async throws {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let display = content.displays.first else { die(1, "no display to capture") }
    let filter = SCContentFilter(display: display, excludingWindows: [])
    let scale = Double(filter.pointPixelScale)
    let config = SCStreamConfiguration()
    config.sourceRect = region
    config.width = Int(region.width * scale)
    config.height = Int(region.height * scale)
    config.pixelFormat = kCVPixelFormatType_32BGRA
    config.colorSpaceName = CGColorSpace.sRGB
    config.showsCursor = false
    config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
    config.queueDepth = 8
    let reel = Reel(box: box), pauses = Pauses()
    let queue = DispatchQueue(label: "capsule-watch")
    let limit = Date().timeIntervalSince1970 + seconds
    // The first frame is the state before anything the caller does.
    let stream = try await startStream(filter, config, to: reel, on: queue, within: seconds)
    print("ready")

    var times: [String: Double] = [:]
    var answer: [String] = [], answered = box == nil, waited = 0.0
    func note(_ what: String, until end: Double) {
        guard let up = times["up"] else { return }
        answer.append(String(format: "box \(what) %.0f ms after up, the guest paused for %.0f ms of them",
                             (end - up) * 1000, pauses.between(up, end) * 1000))
    }
    while true {
        for line in ((try? String(contentsOfFile: marksPath, encoding: .utf8)) ?? "").split(separator: "\n") {
            let words = line.split(separator: " ")
            if words.count == 2, let t = Double(words[0]), times[String(words[1])] == nil {
                times[String(words[1])] = t
            }
        }
        let now = Date().timeIntervalSince1970
        if !answered, let up = times["up"] {
            let seen = queue.sync { reel.frames.map { (time: $0.time, differs: $0.boxDiffers) } }
            if let drawn = seen.first(where: { $0.differs })?.time {
                let bare = seen.first { $0.time > drawn && !$0.differs }?.time
                (times["drawn"], times["bare"]) = (drawn, bare)
                if bare != nil || now > drawn + bareWithin {
                    note("drawn", until: drawn)
                    note(bare == nil ? "not bare" : "bare", until: bare ?? now)
                    answered = true
                }
            } else if now > up + drawnWithin {
                note("not drawn", until: now)
                answered = true
            }
        }
        // Once the box has answered, a mark that has not come never will.
        let due = picks.compactMap { p in
            times[p.mark].map { $0 + p.ms / 1000 } ?? (box != nil && answered ? nil : .infinity)
        }.max() ?? 0
        // A newer frame than the last pick means that none is on its way. The wait counts
        // the turns of this loop: a pause of the guest brings no frame nearer.
        if now > due { waited += 0.02 }
        if answered, now > due, queue.sync(execute: { reel.newest }) >= due || waited > deliveredWithin { break }
        let late = picks.filter { (times[$0.mark] ?? .infinity) + $0.ms / 1000 > now }.map(\.name)
            + (answered ? [] : ["answer about the box"])
        guard now < limit || late.isEmpty else {
            die(1, "no " + late.joined(separator: ", ") + " within \(seconds) s")
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    try await stream.stopCapture()
    let frames = queue.sync { reel.frames }
    for p in picks {
        guard let mark = times[p.mark] else { continue }
        let due = mark + p.ms / 1000
        guard let frame = frames.last(where: { $0.time <= due }) else {
            die(1, "\(p.name) is before the first frame")
        }
        let path = "\(prefix)-\(p.name).png"
        writePNG(frame, scale: scale, to: path)
        print(String(format: "%@ %dx%d px, scale %g, drawn %.0f ms before the pick",
                     (path as NSString).lastPathComponent, frame.width, frame.height, scale,
                     (due - frame.time) * 1000))
    }
    answer.forEach { print($0) }
    print("end \(frames.count)")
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
    let pid = watchedPid()
    Task {
        do { try await watchPixels(pid: pid, seconds: seconds, points: points) }
        catch { die(1, "no capture: \(error.localizedDescription)") }
        exit(0)
    }
    RunLoop.main.run()
case "frames":
    guard let target = pid_t(args[3]), let seconds = Double(args[4]) else {
        die(2, "frames takes a pid and a number of seconds")
    }
    watchFrames(pid: watchedPid(), target: target, seconds: seconds)
case "film":
    let r = args[3].split(separator: ",").compactMap { Double($0) }
    let box = args.dropFirst(6).first.flatMap { $0.hasPrefix("box=") ? $0.dropFirst(4) : nil }
        .map { $0.split(separator: ",").compactMap { Double($0) } }
    let wanted = args.dropFirst(box == nil ? 6 : 7)
    guard let seconds = Double(args[2]), r.count == 4, box == nil || box?.count == 4, !wanted.isEmpty else {
        die(2, "film takes <seconds> <x,y,w,h> <prefix> <marks-file> [box=<x,y,w,h>] <mark>+<ms>…")
    }
    let picks = wanted.map { arg -> Pick in
        guard let pick = Pick(arg) else { die(2, "not a pick: \(arg)") }
        return pick
    }
    Task {
        do {
            try await film(seconds: seconds, region: CGRect(x: r[0], y: r[1], width: r[2], height: r[3]),
                           prefix: args[4], marksPath: args[5],
                           box: box.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) },
                           picks: picks)
        } catch { die(1, "no capture: \(error.localizedDescription)") }
        exit(0)
    }
    RunLoop.main.run()
default:
    die(2, "unknown mode: \(args[1])")
}
