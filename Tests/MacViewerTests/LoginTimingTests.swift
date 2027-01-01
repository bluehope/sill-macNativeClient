import XCTest
import AppKit
@testable import SillViewer
@testable import MacViewerKit

final class LoginTimingTests: XCTestCase {
    @MainActor
    func testOrderedManualObservationsAndReset() throws {
        _ = NSApplication.shared
        let panel = LoginTimingPanel()
        defer { panel.close() }
        panel.startObservation(at: 1)
        panel.record(0, at: 2)
        XCTAssertEqual(panel.report, LoginTiming())
        panel.update(.locked, LoginTiming())
        panel.startObservation(at: 10)
        panel.startObservation(at: 11)
        panel.record(0, at: 9)
        panel.record(4, at: 11)
        panel.record(2, at: .infinity)
        XCTAssertEqual(panel.report, LoginTiming())
        panel.record(1, at: 10.25)
        panel.record(0, at: 10.4)
        panel.record(1, at: 10.5)
        panel.record(2, at: 10.1)
        XCTAssertNil(panel.report.screenVisibleMS)
        XCTAssertEqual(panel.report.fieldVisibleMS, 250)
        XCTAssertNil(panel.report.focusVisibleMS)
        var auto = LoginTiming()
        auto.lockToSubmissionMS = 165
        panel.update(.locked, auto)
        panel.record(2, at: 10.6)
        panel.update(.unlocked, auto)
        panel.record(3, at: 10.9)
        auto.unlockToSubmissionMS = 44
        panel.update(.unlocked, auto)
        XCTAssertEqual(panel.report.focusVisibleMS, 600)
        XCTAssertNil(panel.report.firstResponseMS)
        let json = try JSONEncoder().encode(panel.report)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Int])
        XCTAssertEqual(saved, ["lockToSubmissionMS":165, "unlockToSubmissionMS":44,
                               "fieldVisibleMS":250, "focusVisibleMS":600])
        panel.update(.locked, LoginTiming())
        XCTAssertEqual(panel.report, LoginTiming())
        panel.startObservation(at: 20)
        panel.record(0, at: 20.1)
        panel.update(.unavailable, LoginTiming())
        XCTAssertEqual(panel.report, LoginTiming())
    }

    @MainActor
    func testNonactivatingControlsAndNumericExport() throws {
        _ = NSApplication.shared
        let panel = LoginTimingPanel()
        defer { panel.close() }
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        let content = try XCTUnwrap(panel.contentView)
        let stack = try XCTUnwrap(content.subviews.compactMap { $0 as? NSStackView }.first)
        let buttons = stack.arrangedSubviews.compactMap { $0 as? NSButton }
        let marks = stack.arrangedSubviews.compactMap { ($0 as? NSStackView)?.arrangedSubviews.first as? NSButton }
        XCTAssertEqual(buttons.count, 2)
        XCTAssertEqual(marks.count, 4)
        XCTAssertTrue((marks + buttons).allSatisfy { !$0.isEnabled })
        let key = NSApp.keyWindow
        panel.update(.locked, LoginTiming())
        buttons[0].performClick(nil)
        for mark in marks {
            XCTAssertTrue(mark.isEnabled)
            mark.performClick(nil)
            XCTAssertFalse(mark.isEnabled)
            XCTAssertTrue(NSApp.keyWindow === key)
            XCTAssertFalse(panel.isKeyWindow)
        }
        XCTAssertFalse(buttons[1].isEnabled)
        panel.update(.unlocked, LoginTiming())
        XCTAssertTrue(buttons[1].isEnabled)
        let data = try JSONEncoder().encode(panel.report)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Int])
        XCTAssertEqual(Set(saved.keys), ["screenVisibleMS", "fieldVisibleMS", "focusVisibleMS", "firstResponseMS"])
        XCTAssertTrue(saved.values.allSatisfy { $0 >= 0 })
        content.layoutSubtreeIfNeeded()
        for row in stack.arrangedSubviews.compactMap({ $0 as? NSStackView }) {
            for label in row.arrangedSubviews.compactMap({ $0 as? NSTextField }) {
                XCTAssertGreaterThanOrEqual(label.frame.width + 1, label.intrinsicContentSize.width, label.stringValue)
            }
        }
        if let path = ProcessInfo.processInfo.environment["SILL_TEST_LOGIN_PANEL"] {
            let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: path), options: .withoutOverwriting)
        }
        XCTAssertTrue(content.bounds.contains(stack.frame), "\(stack.frame) within \(content.bounds)")
        panel.reset()
        XCTAssertFalse(buttons[1].isEnabled)
        XCTAssertEqual(try JSONEncoder().encode(panel.report), Data("{}".utf8))
    }

    @MainActor
    func testOnlyFirstKeyAfterBoundary() async {
        var states = [LoginObserver.Phase]()
        var values = [LoginTiming]()
        let tracker = LoginObserver { state, timing in states.append(state); values.append(timing) }
        tracker.state(locked: false, at: 5)
        tracker.submitted(at: 6)
        tracker.state(locked: true, at: 8)
        tracker.state(locked: true, at: 8.1)
        tracker.submitted(at: 7)
        tracker.submitted(at: 8.235)
        tracker.submitted(at: 8.4)
        tracker.state(locked: false, at: 16)
        tracker.state(locked: false, at: 16.05)
        tracker.submitted(at: 16.073)
        tracker.state(locked: true, at: 18)
        tracker.invalidate()
        tracker.submitted(at: 19)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(states, [.waiting,.locked,.locked,.unlocked,.unlocked,.locked,.unavailable])
        XCTAssertEqual(values.compactMap(\.lockToSubmissionMS), [235,235,235])
        XCTAssertEqual(values.compactMap(\.unlockToSubmissionMS), [73])
        XCTAssertEqual(values.suffix(2), [LoginTiming(), LoginTiming()])
    }

    @MainActor
    func testAlreadyLockedDoesNotInventFirstFrame() async {
        var values = [LoginTiming]()
        let tracker = LoginObserver { _, timing in values.append(timing) }
        tracker.state(locked: true, at: 99)
        tracker.submitted(at: 100)
        tracker.state(locked: false, at: 202)
        tracker.submitted(at: 202.047)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(values.count, 3)
        XCTAssertTrue(values.allSatisfy { $0.lockToSubmissionMS == nil })
        XCTAssertEqual(values.compactMap(\.unlockToSubmissionMS), [47])
    }
}
