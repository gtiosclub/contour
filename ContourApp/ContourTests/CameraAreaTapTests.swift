//
//  CameraAreaTapTests.swift
//  ContourTests
//
//  What a tap on the open camera area does. Whether the area lines up with the
//  status and the tray only the screen can show.
//

import Testing
@testable import ContourApp

@Suite("Camera area tap")
struct CameraAreaTapTests {

    private func action(available: Bool = true, scanning: Bool = false, scanned: Bool = false,
                        listening: Bool = false, busy: Bool = false, inPlan: Bool = false) -> CameraAreaTap {
        CameraAreaTap.action(available: available, scanning: scanning, scanned: scanned,
                             listening: listening, busy: busy, inPlan: inPlan)
    }

    @Test("The first tap scans, and a tap after a failed scan scans again")
    func scansFirst() {
        #expect(action() == .scan)
    }

    @Test("A tap while a scan runs does nothing, so there's never a second scan")
    func noDoubleScan() {
        #expect(action(scanning: true, busy: true) == .none)
        #expect(action(scanning: true, scanned: true, busy: true) == .none)
    }

    @Test("Once the panel is scanned a tap opens the microphone, and the next one stops it")
    func listensOnceScanned() {
        #expect(action(scanned: true) == .listen)
        #expect(action(scanned: true, listening: true, busy: true) == .listen)
    }

    @Test("Guiding to one key, a tap opens the mic; in a plan, even while it listens for next, a tap does nothing")
    func plansAreLeftAlone() {
        #expect(action(scanned: true) == .listen)
        #expect(action(scanned: true, listening: true, busy: true, inPlan: true) == .none)
        #expect(action(scanned: true, inPlan: true) == .none)
    }

    @Test("Working on a request, a tap does nothing")
    func leavesWorkAlone() {
        #expect(action(scanned: true, busy: true) == .none)
    }

    @Test("Without a working camera a tap does nothing", arguments: [false, true])
    func needsTheCamera(scanned: Bool) {
        #expect(action(available: false, scanned: scanned) == .none)
    }
}
