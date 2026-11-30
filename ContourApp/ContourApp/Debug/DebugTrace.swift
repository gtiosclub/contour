import AVFoundation
import Foundation
import os
import Synchronization
import UIKit

/// A flight recorder for live tests: a line of JSON for each thing that changed,
/// so a run that went wrong at the microwave can be read back step by step.
///
/// Debug builds keep one file per launch in Documents/Traces, and
/// Scripts/pull-traces.sh copies them to the Mac. Every line is also logged as
/// edu.gatech.contour, category Trace, to watch live in Console. In Release every
/// call does nothing, and its fields are never worked out.
///
/// Log changes, not frames: guidance has its own summary once a second, in
/// GuidanceTrace.
nonisolated enum DebugTrace {

    /// Adds `event` to the trace, with flat `fields`. `every` keeps an event that
    /// comes fast, like words as they're heard, to one per that many seconds.
    static func log(_ event: String, _ fields: @autoclosure () -> [String: any TraceValue] = [:],
                    every: Double? = nil) {
        #if DEBUG
        recorder.log(event, fields(), every: every)
        #endif
    }

    /// One camera frame delivered, for guidance's summary. Counted, never logged.
    static func cameraFrame() {
        #if DEBUG
        cameraFrames.add(1, ordering: .relaxed)
        #endif
    }

    static func ms(_ duration: Duration) -> Int { Int((duration / .milliseconds(1)).rounded()) }

    static func ms(since start: ContinuousClock.Instant) -> Int { ms(start.duration(to: .now)) }

    /// Starts this launch's trace with what tells one build and phone from
    /// another, and follows what the system does to the app: the background,
    /// quitting, memory, heat and audio.
    @MainActor static func launch() {
        #if DEBUG
        let info = Bundle.main.infoDictionary ?? [:]
        // There's no commit in the bundle. The binary's date tells builds apart.
        let binary = try? Bundle.main.executableURL?.resourceValues(forKeys: [.contentModificationDateKey])
        log("app.launch", ["version": info["CFBundleShortVersionString"] as? String,
                           "build": info["CFBundleVersion"] as? String,
                           "binaryDate": binary?.contentModificationDate?.formatted(.iso8601),
                           "device": machine, "ios": UIDevice.current.systemVersion,
                           "voiceOver": UIAccessibility.isVoiceOverRunning,
                           "file": recorder.file.lastPathComponent])
        observeTheSystem()
        #endif
    }

    #if DEBUG
    static let recorder = TraceRecorder(directory: .documentsDirectory.appending(path: "Traces", directoryHint: .isDirectory))
    static let cameraFrames = Atomic<Int>(0)

    /// The hardware model, like iPhone17,1.
    private static var machine: String {
        var system = utsname()
        uname(&system)
        return withUnsafeBytes(of: system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    @MainActor private static func observeTheSystem() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, _ handle: @escaping @Sendable (Notification) -> Void) {
            _ = center.addObserver(forName: name, object: nil, queue: nil, using: handle)
        }
        on(UIApplication.didEnterBackgroundNotification) { _ in recorder.save() }
        on(UIApplication.willTerminateNotification) { _ in
            log("app.terminate")
            recorder.flush()
        }
        on(UIApplication.didReceiveMemoryWarningNotification) { _ in log("app.memoryWarning") }
        on(ProcessInfo.thermalStateDidChangeNotification) { _ in log("app.thermal", ["state": thermalState]) }
        on(AVAudioSession.interruptionNotification) { log("audio.interruption", interruption($0.userInfo)) }
        on(AVAudioSession.routeChangeNotification) { log("audio.route", routeChange($0.userInfo)) }
        on(AVAudioSession.mediaServicesWereResetNotification) { _ in log("audio.reset") }
    }

    private static var thermalState: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
    }

    private static func interruption(_ info: [AnyHashable: Any]?) -> [String: any TraceValue] {
        // Raw values, as InterruptionType and InterruptionOptions are deprecated in
        // iOS 27: type 1 is began and 0 ended, and option 1 is shouldResume.
        let type = info?[AVAudioSessionInterruptionTypeKey] as? UInt
        let options = info?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
        let reason = (info?[AVAudioSessionInterruptionReasonKey] as? UInt).flatMap(AVAudioSession.InterruptionReason.init)
        let why: String? = switch reason {
        case .default: "default"
        case .builtInMicMuted: "builtInMicMuted"
        case .routeDisconnected: "routeDisconnected"
        case let other?: "\(other.rawValue)"
        case nil: nil
        }
        return ["type": type == 1 ? "began" : type == 0 ? "ended" : "unknown", "reason": why,
                "shouldResume": options & 1 != 0]
    }

    private static func routeChange(_ info: [AnyHashable: Any]?) -> [String: any TraceValue] {
        let reason = (info?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
        let why: String = switch reason {
        case .newDeviceAvailable: "newDevice"
        case .oldDeviceUnavailable: "oldDeviceGone"
        case .categoryChange: "categoryChange"
        case .override: "override"
        case .wakeFromSleep: "wakeFromSleep"
        case .noSuitableRouteForCategory: "noSuitableRoute"
        case .routeConfigurationChange: "configurationChange"
        default: "unknown"
        }
        let session = AVAudioSession.sharedInstance()
        func ports(_ ports: [AVAudioSessionPortDescription]) -> String {
            ports.map { "\($0.portType.rawValue): \($0.portName)" }.joined(separator: ", ")
        }
        return ["reason": why, "category": session.category.rawValue,
                "outputs": ports(session.currentRoute.outputs), "inputs": ports(session.currentRoute.inputs)]
    }
    #endif
}

/// What a trace field can be: text, a whole number, a number or a flag, or
/// `nil`, written as null.
nonisolated protocol TraceValue: Sendable {
    /// This value as JSON.
    var traceJSON: String { get }
}

nonisolated extension String: TraceValue {
    var traceJSON: String {
        var json = "\""
        for scalar in unicodeScalars {
            switch scalar {
            case "\"": json += "\\\""
            case "\\": json += "\\\\"
            case "\n": json += "\\n"
            case "\r": json += "\\r"
            case "\t": json += "\\t"
            case _ where scalar.value < 0x20: json += String(format: "\\u%04x", scalar.value)
            default: json.unicodeScalars.append(scalar)
            }
        }
        return json + "\""
    }
}

nonisolated extension Int: TraceValue {
    var traceJSON: String { String(self) }
}

nonisolated extension Double: TraceValue {
    /// JSON has no infinity or NaN.
    var traceJSON: String { isFinite ? String(self) : "null" }
}

nonisolated extension Bool: TraceValue {
    var traceJSON: String { self ? "true" : "false" }
}

nonisolated extension Optional: TraceValue where Wrapped: TraceValue {
    var traceJSON: String { self?.traceJSON ?? "null" }
}

#if DEBUG
/// One launch's trace file. Lines are put together and written on `queue`, a
/// second at a time, so logging never waits on the disk. Nothing here throws:
/// a trace that can't be written is lost, and the app carries on.
nonisolated final class TraceRecorder: @unchecked Sendable {
    let directory: URL
    let file: URL
    /// The most a file holds. Then it ends with a trace.full line.
    let maxBytes: Int
    /// The newest traces kept, this one included.
    let keep: Int
    private let started = ContinuousClock.now
    private let logger: Logger?
    private let queue = DispatchQueue(label: "edu.gatech.contour.trace", qos: .utility)
    private var timer: DispatchSourceTimer?

    // Only on `queue`.
    private var handle: FileHandle?
    private var pending = Data()
    private var written = 0
    private var full = false
    private var failed = false
    private var lastTimes: [String: Double] = [:]
    private let wallClock: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .current
        return formatter
    }()

    /// Starts a trace named for now, in local time, so names sort oldest first.
    init(directory: URL, name: String = TraceRecorder.name(for: Date()), maxBytes: Int = 8_000_000, keep: Int = 30,
         logger: Logger? = Logger(subsystem: "edu.gatech.contour", category: "Trace")) {
        self.directory = directory
        file = directory.appending(path: name + ".jsonl")
        self.maxBytes = maxBytes
        self.keep = keep
        self.logger = logger
        queue.async { self.open() }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.write() }
        timer.resume()
        self.timer = timer
    }

    deinit {
        timer?.cancel()
        try? handle?.close()
    }

    static func name(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter.string(from: date)
    }

    func log(_ event: String, _ fields: [String: any TraceValue], every: Double? = nil) {
        let now = ContinuousClock.now
        let wall = Date()
        queue.async { self.add(event, fields, at: now, wall: wall, every: every) }
    }

    /// Writes what's waiting, without waiting for it.
    func save() {
        queue.async { self.write() }
    }

    /// Writes what's waiting, and returns once it's on disk.
    func flush() {
        queue.sync { write() }
    }

    /// How many traces are on the phone.
    func count() -> Int { (try? names().count) ?? 0 }

    private func add(_ event: String, _ fields: [String: any TraceValue], at now: ContinuousClock.Instant,
                     wall: Date, every: Double?) {
        let seconds = started.duration(to: now) / .seconds(1)
        if let every {
            if let last = lastTimes[event], seconds - last < every { return }
            lastTimes[event] = seconds
        }
        let text = line(event, fields, seconds: seconds, wall: wall)
        logger?.info("\(text, privacy: .public)")
        guard !full else { return }
        // Room is always left for the line that says the file is full.
        let room = 300
        if written + pending.count + text.utf8.count + 1 + room > maxBytes {
            full = true
            pending.append(contentsOf: (line("trace.full", ["bytes": written + pending.count], seconds: seconds,
                                             wall: wall) + "\n").utf8)
            write()
            return
        }
        pending.append(contentsOf: (text + "\n").utf8)
        if pending.count >= 64 * 1024 { write() }
    }

    /// `{"t":…,"wall":…,"ev":…}` and then the fields, by name.
    private func line(_ event: String, _ fields: [String: any TraceValue], seconds: Double, wall: Date) -> String {
        var text = "{\"t\":" + String(format: "%.3f", seconds) + ",\"wall\":" + wallClock.string(from: wall).traceJSON
            + ",\"ev\":" + event.traceJSON
        for key in fields.keys.sorted() {
            text += "," + key.traceJSON + ":" + (fields[key]?.traceJSON ?? "null")
        }
        return text + "}"
    }

    private func open() {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            if !FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            let handle = try FileHandle(forWritingTo: file)
            written = Int(try handle.seekToEnd())
            self.handle = handle
            prune()
        } catch {
            fail(error)
        }
    }

    /// Drops the oldest traces past `keep`, never this one.
    private func prune() {
        guard let names = try? names() else { return }
        for name in names.filter({ $0 != file.lastPathComponent }).dropLast(max(keep - 1, 0)) {
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    private func write() {
        guard !pending.isEmpty else { return }
        defer { pending.removeAll(keepingCapacity: true) }
        guard let handle else { return }
        do {
            try handle.write(contentsOf: pending)
            written += pending.count
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: any Error) {
        handle = nil
        guard !failed else { return }
        failed = true
        logger?.error("Trace not saved: \(String(describing: error), privacy: .public)")
    }

    /// Each trace's file name, oldest first.
    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }.map(\.lastPathComponent).sorted()
    }
}
#endif
