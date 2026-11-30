//
//  DebugTraceTests.swift
//  ContourTests
//
//  The debug flight recorder: a JSON line for each change in a live test.
//

import Foundation
import Testing
@testable import ContourApp

@Suite("Debug trace")
struct DebugTraceTests {
    private let folder = FileManager.default.temporaryDirectory
        .appending(path: "DebugTraceTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    private func recorder(name: String = "2026-12-02-100000", maxBytes: Int = 8_000_000) -> TraceRecorder {
        TraceRecorder(directory: folder, name: name, maxBytes: maxBytes, logger: nil)
    }

    private func text(of trace: TraceRecorder) throws -> String {
        trace.flush()
        return try String(contentsOf: trace.file, encoding: .utf8)
    }

    private func events(in trace: TraceRecorder) throws -> [[String: Any]] {
        try text(of: trace).split(separator: "\n").map { line in
            try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
        }
    }

    private func traces() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
            .filter { $0.hasSuffix(".jsonl") }.sorted()
    }

    private func makeTraces(_ names: [String]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in names {
            FileManager.default.createFile(atPath: folder.appending(path: name).path(percentEncoded: false),
                                           contents: Data("{}\n".utf8))
        }
    }

    @Test("Each event is one line of JSON: the time, the wall clock, its name, then its fields")
    func writesJSONLines() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let trace = recorder()
        let tricky = "Say \"next\"\n\tthen \\ on 👍 \u{1}"
        trace.log("scan.start", [:])
        trace.log("scan.result", ["line": tricky, "ms": 812, "ratio": 0.25, "ready": true, "error": String?.none])
        trace.log("app.thermal", ["state": "fair", "infinite": Double.infinity])

        let lines = try events(in: trace)
        #expect(lines.map { $0["ev"] as? String } == ["scan.start", "scan.result", "app.thermal"])
        let result = lines[1]
        #expect(result["line"] as? String == tricky)
        #expect(result["ms"] as? Int == 812)
        #expect(result["ratio"] as? Double == 0.25)
        #expect(result["ready"] as? Bool == true)
        #expect(result["error"] is NSNull)
        #expect(lines[2]["infinite"] is NSNull)

        // Seconds since the trace started, to the millisecond, never going back.
        let raw = try text(of: trace)
        #expect(raw.wholeMatch(of: /(\{"t":\d+\.\d{3},"wall":"[^"]+","ev":"[a-z.]+".*\}\n){3}/) != nil)
        let times = lines.compactMap { $0["t"] as? Double }
        #expect(times.count == 3 && times == times.sorted() && times.allSatisfy { (0..<60).contains($0) })
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let stamp = try #require(lines[0]["wall"] as? String)
        let wall = try #require(formatter.date(from: stamp))
        #expect(abs(wall.timeIntervalSinceNow) < 60)
    }

    @Test("Keeps the newest 30 traces, this one included, and nothing else is touched")
    func keepsTheNewest30() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeTraces((1...35).map { String(format: "2026-11-%02d-120000.jsonl", $0) } + ["notes.txt"])

        let trace = recorder(name: "2026-12-02-100000")
        trace.flush()

        let kept = try traces()
        #expect(kept.count == 30)
        // 36 with this one, so the 6 oldest go.
        #expect(kept.first == "2026-11-07-120000.jsonl")
        #expect(kept.last == "2026-12-02-100000.jsonl")
        #expect(trace.count() == 30)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "notes.txt").path(percentEncoded: false)))
    }

    @Test("Never drops its own file, even when it sorts oldest")
    func keepsItsOwnFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try makeTraces((1...35).map { String(format: "2026-11-%02d-120000.jsonl", $0) })

        let trace = recorder(name: "2026-01-01-000000")
        trace.log("app.launch", [:])
        trace.flush()

        let kept = try traces()
        #expect(kept.count == 30)
        #expect(kept.first == "2026-01-01-000000.jsonl")
        #expect(kept.dropFirst().first == "2026-11-07-120000.jsonl")
        #expect(try events(in: trace).count == 1)
    }

    @Test("Stops at the size cap, ending on one trace.full line")
    func stopsWhenFull() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let trace = recorder(maxBytes: 2_000)
        for index in 0..<200 { trace.log("guide.gap", ["gap": "No fingertip seen.", "index": index]) }

        let lines = try events(in: trace)
        let size = try #require(try trace.file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        #expect(size <= 2_000)
        #expect(lines.count > 5)
        #expect(lines.last?["ev"] as? String == "trace.full")
        #expect(lines.filter { $0["ev"] as? String == "trace.full" }.count == 1)

        // Nothing more is written once it's full.
        trace.log("scan.start", [:])
        #expect(try events(in: trace).count == lines.count)
    }

    @Test("An event logged with every: is kept to one per that many seconds")
    func throttles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let trace = recorder()
        for words in ["start", "start the", "start the microwave"] {
            trace.log("voice.partial", ["text": words], every: 60)
        }
        // Another event has its own clock.
        trace.log("voice.end", ["heard": "start the microwave"], every: 60)

        let lines = try events(in: trace)
        #expect(lines.map { $0["ev"] as? String } == ["voice.partial", "voice.end"])
        #expect(lines.first?["text"] as? String == "start")
    }

    @Test("A folder that can't be written loses the trace, and logging carries on")
    func survivesAnUnwritableFolder() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        // A file where the folder should be.
        FileManager.default.createFile(atPath: folder.path(percentEncoded: false), contents: Data())

        let trace = recorder()
        for index in 0..<100 { trace.log("scan.photo", ["index": index]) }
        trace.flush()

        #expect(!FileManager.default.fileExists(atPath: trace.file.path(percentEncoded: false)))
        #expect(trace.count() == 0)
    }
}
