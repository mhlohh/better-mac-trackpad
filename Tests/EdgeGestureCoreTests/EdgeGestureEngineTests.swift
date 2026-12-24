import EdgeGestureCore
import XCTest

final class EdgeGestureEngineTests: XCTestCase {
    private func frame(_ touches: [TouchSample], time: Double = 0.0) -> TouchFrame {
        TouchFrame(deviceID: 1, timestamp: time, touches: touches)
    }

    private func touch(
        id: Int = 1,
        x: Double,
        y: Double,
        phase: TouchPhase = .touching,
        size: Double = 0.9,
        time: Double = 0.0
    ) -> TouchSample {
        TouchSample(id: id, x: x, y: y, phase: phase, size: size, timestamp: time)
    }

    func testRightEdgeSlideUpIncreasesVolumeAndDownDecreases() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(edgeWidthRatio: 0.12, volumeSensitivity: 1.5))

        // Land on right edge.
        let armEvents = engine.process(frame: frame([touch(x: 0.95, y: 0.30, phase: .makeTouch)]))
        XCTAssertEqual(engine.state, .armed(.right))
        XCTAssertTrue(armEvents.contains(.stateChanged(.armed(.right))))

        // Move up past deadzone (0.30 -> 0.40, dy = +0.10, delta = +0.15).
        let upEvents = engine.process(frame: frame([touch(x: 0.95, y: 0.40)]))
        XCTAssertEqual(engine.state, .sliding(.right))
        XCTAssertTrue(upEvents.contains(.began(zone: .right)))
        if case let .changed(zone, delta, rawDY) = upEvents.first(where: {
            if case .changed = $0 { return true }
            return false
        }) {
            XCTAssertEqual(zone, .right)
            XCTAssertEqual(rawDY, 0.10, accuracy: 1e-6)
            XCTAssertEqual(delta, 0.15, accuracy: 1e-6)
        } else {
            XCTFail("Expected changed event on upward right-edge slide")
        }

        // Slide back down (0.40 -> 0.25, dy = -0.15, delta = -0.225).
        let downEvents = engine.process(frame: frame([touch(x: 0.95, y: 0.25)]))
        if case let .changed(zone, delta, rawDY) = downEvents.first {
            XCTAssertEqual(zone, .right)
            XCTAssertEqual(rawDY, -0.15, accuracy: 1e-6)
            XCTAssertEqual(delta, -0.225, accuracy: 1e-6)
        } else {
            XCTFail("Expected changed event on downward right-edge slide")
        }

        // Lift finger.
        let endEvents = engine.process(frame: frame([]))
        XCTAssertEqual(engine.state, .idle)
        XCTAssertTrue(endEvents.contains(.ended(zone: .right)))
    }

    func testLeftEdgeSlideUpIncreasesBrightnessAndDownDecreases() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(edgeWidthRatio: 0.12, brightnessSensitivity: 1.0))

        _ = engine.process(frame: frame([touch(x: 0.04, y: 0.20, phase: .makeTouch)]))
        XCTAssertEqual(engine.state, .armed(.left))

        let upEvents = engine.process(frame: frame([touch(x: 0.04, y: 0.35)]))
        XCTAssertEqual(engine.state, .sliding(.left))
        XCTAssertTrue(upEvents.contains(.began(zone: .left)))
        if case let .changed(zone, delta, _) = upEvents.first(where: {
            if case .changed = $0 { return true }
            return false
        }) {
            XCTAssertEqual(zone, .left)
            XCTAssertEqual(delta, 0.15, accuracy: 1e-6)
        } else {
            XCTFail("Expected brightness increase event")
        }

        let downEvents = engine.process(frame: frame([touch(x: 0.04, y: 0.15)]))
        if case let .changed(zone, delta, _) = downEvents.first {
            XCTAssertEqual(zone, .left)
            XCTAssertEqual(delta, -0.20, accuracy: 1e-6)
        } else {
            XCTFail("Expected brightness decrease event")
        }
    }

    func testInvertFlagsFlipEachSideIndependently() {
        let settings = EdgeSettings(
            volumeSensitivity: 1.0,
            brightnessSensitivity: 1.0,
            invertVolume: true,
            invertBrightness: false
        )
        let engine = EdgeGestureEngine(settings: settings)

        // Right edge inverted: up -> negative delta.
        _ = engine.process(frame: frame([touch(x: 0.96, y: 0.20)]))
        let volEvents = engine.process(frame: frame([touch(x: 0.96, y: 0.30)]))
        if case let .changed(zone, delta, _) = volEvents.first(where: {
            if case .changed = $0 { return true }
            return false
        }) {
            XCTAssertEqual(zone, .right)
            XCTAssertEqual(delta, -0.10, accuracy: 1e-6)
        } else {
            XCTFail("Expected inverted volume delta")
        }

        _ = engine.process(frame: frame([]))

        // Left edge not inverted: up -> positive delta.
        _ = engine.process(frame: frame([touch(x: 0.05, y: 0.20)]))
        let briEvents = engine.process(frame: frame([touch(x: 0.05, y: 0.30)]))
        if case let .changed(zone, delta, _) = briEvents.first(where: {
            if case .changed = $0 { return true }
            return false
        }) {
            XCTAssertEqual(zone, .left)
            XCTAssertEqual(delta, 0.10, accuracy: 1e-6)
        } else {
            XCTFail("Expected non-inverted brightness delta")
        }
    }

    func testCenterTouchDraggingIntoEdgeDoesNotTrigger() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(edgeWidthRatio: 0.15))

        _ = engine.process(frame: frame([touch(x: 0.50, y: 0.50)]))
        XCTAssertEqual(engine.state, .cancelled)

        // Drag into right edge and move vertically — must remain cancelled.
        let drag1 = engine.process(frame: frame([touch(x: 0.96, y: 0.50)]))
        let drag2 = engine.process(frame: frame([touch(x: 0.96, y: 0.80)]))
        XCTAssertEqual(engine.state, .cancelled)
        XCTAssertTrue(drag1.isEmpty)
        XCTAssertTrue(drag2.isEmpty)

        // Lifting resets to idle.
        _ = engine.process(frame: frame([]))
        XCTAssertEqual(engine.state, .idle)
    }

    func testSmallJitterBelowDeadzoneDoesNotSlide() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(activationDeadzone: 0.02))

        _ = engine.process(frame: frame([touch(x: 0.95, y: 0.50)]))
        let jitter = engine.process(frame: frame([touch(x: 0.952, y: 0.51)]))
        XCTAssertEqual(engine.state, .armed(.right))
        XCTAssertTrue(jitter.isEmpty)
    }

    func testHorizontalSwipeInsideEdgeCancels() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(activationDeadzone: 0.018))

        _ = engine.process(frame: frame([touch(x: 0.95, y: 0.50)]))
        let events = engine.process(frame: frame([touch(x: 0.90, y: 0.505)]))
        XCTAssertEqual(engine.state, .cancelled)
        XCTAssertTrue(events.contains(.cancelled(previousZone: .right)))
    }

    func testSecondFingerCancelsActiveSlideUntilAllLift() {
        let engine = EdgeGestureEngine()

        _ = engine.process(frame: frame([touch(id: 1, x: 0.95, y: 0.30)]))
        _ = engine.process(frame: frame([touch(id: 1, x: 0.95, y: 0.40)]))
        XCTAssertTrue(engine.isSliding)

        let multi = engine.process(frame: frame([
            touch(id: 1, x: 0.95, y: 0.45),
            touch(id: 2, x: 0.50, y: 0.45)
        ]))
        XCTAssertEqual(engine.state, .cancelled)
        XCTAssertFalse(engine.isSliding)
        XCTAssertTrue(multi.contains(.cancelled(previousZone: .right)))

        // Dropping back to 1 finger without lifting all stays cancelled.
        _ = engine.process(frame: frame([touch(id: 1, x: 0.95, y: 0.60)]))
        XCTAssertEqual(engine.state, .cancelled)

        // Full lift re-arms on next touch.
        _ = engine.process(frame: frame([]))
        XCTAssertEqual(engine.state, .idle)
    }

    func testOversizedPalmContactRejected() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(maxSingleTouchSize: 2.5))
        _ = engine.process(frame: frame([touch(x: 0.95, y: 0.50, size: 4.2)]))
        XCTAssertEqual(engine.state, .cancelled)
    }

    func testLateralDriftCancelsActiveSlide() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(maxLateralDriftRatio: 0.08))

        _ = engine.process(frame: frame([touch(x: 0.95, y: 0.30)]))
        _ = engine.process(frame: frame([touch(x: 0.95, y: 0.40)]))
        XCTAssertEqual(engine.state, .sliding(.right))

        let drift = engine.process(frame: frame([touch(x: 0.80, y: 0.45)]))
        XCTAssertEqual(engine.state, .cancelled)
        XCTAssertTrue(drift.contains(.cancelled(previousZone: .right)))
    }

    func testDisablingMidSlideEndsGracefully() {
        let engine = EdgeGestureEngine()

        _ = engine.process(frame: frame([touch(x: 0.05, y: 0.30)]))
        _ = engine.process(frame: frame([touch(x: 0.05, y: 0.40)]))
        XCTAssertEqual(engine.state, .sliding(.left))

        var disabled = engine.settings
        disabled.isEnabled = false
        let events = engine.updateSettings(disabled)
        XCTAssertEqual(engine.state, .idle)
        XCTAssertTrue(events.contains(.ended(zone: .left)))
    }

    func testHapticDetentTrackerEmitsTicksAndSingleBoundHit() {
        var tracker = HapticDetentTracker(stepCount: 16)
        tracker.reset(initialValue: 0.50)

        XCTAssertNil(tracker.update(value: 0.51))
        XCTAssertEqual(tracker.update(value: 0.57), .step)
        XCTAssertNil(tracker.update(value: 0.58))
        XCTAssertEqual(tracker.update(value: 1.00), .bound)
        XCTAssertNil(tracker.update(value: 1.00))
        XCTAssertEqual(tracker.update(value: 0.00), .bound)
        XCTAssertNil(tracker.update(value: 0.00))
    }

    func testSettingsStoreRoundTripAndClamping() {
        let suiteName = "com.mhlohh.BetterMacTrackpad.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        var settings = EdgeSettings(
            isEnabled: false,
            edgeWidthRatio: 0.99,
            volumeSensitivity: 9.0,
            brightnessSensitivity: 0.01,
            invertVolume: true,
            invertBrightness: true,
            suppressCursor: false,
            hudEnabled: false,
            hapticsEnabled: false
        )
        store.save(settings)

        let loaded = store.load()
        XCTAssertFalse(loaded.isEnabled)
        XCTAssertEqual(loaded.edgeWidthRatio, EdgeSettings.maxEdgeWidthRatio, accuracy: 1e-6)
        XCTAssertEqual(loaded.volumeSensitivity, EdgeSettings.maxSensitivity, accuracy: 1e-6)
        XCTAssertEqual(loaded.brightnessSensitivity, EdgeSettings.minSensitivity, accuracy: 1e-6)
        XCTAssertTrue(loaded.invertVolume)
        XCTAssertTrue(loaded.invertBrightness)
        XCTAssertFalse(loaded.suppressCursor)
        XCTAssertFalse(loaded.hudEnabled)
        XCTAssertFalse(loaded.hapticsEnabled)

        // Ensure partial legacy JSON merges safely over defaults.
        let partial = Data("{\"edgeWidthRatio\": 0.18, \"invertVolume\": true}".utf8)
        let merged = SettingsStore.decodeMergingDefaults(from: partial)
        XCTAssertEqual(merged.edgeWidthRatio, 0.18, accuracy: 1e-6)
        XCTAssertTrue(merged.invertVolume)
        XCTAssertTrue(merged.isEnabled)
        XCTAssertEqual(merged.brightnessSensitivity, EdgeSettings.defaultSensitivity, accuracy: 1e-6)
        settings.normalize()
        XCTAssertEqual(settings.edgeWidthRatio, EdgeSettings.maxEdgeWidthRatio, accuracy: 1e-6)
    }

    func testTopRightCornerDoubleTapEmitsMuteEvent() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(edgeWidthRatio: 0.12))

        // First quick tap in top-right corner.
        _ = engine.process(frame: frame([touch(x: 0.94, y: 0.90, phase: .makeTouch)], time: 1.00))
        let firstLift = engine.process(frame: frame([], time: 1.08))
        XCTAssertFalse(firstLift.contains(.topRightDoubleTapped))

        // Second quick tap within doubleTapWindow.
        _ = engine.process(frame: frame([touch(x: 0.95, y: 0.89, phase: .makeTouch)], time: 1.22))
        let secondLift = engine.process(frame: frame([], time: 1.30))
        XCTAssertTrue(secondLift.contains(.topRightDoubleTapped))
    }

    func testBottomRightDoubleTapDoesNotEmitMuteEvent() {
        let engine = EdgeGestureEngine(settings: EdgeSettings(edgeWidthRatio: 0.12))

        _ = engine.process(frame: frame([touch(x: 0.94, y: 0.25, phase: .makeTouch)], time: 1.00))
        _ = engine.process(frame: frame([], time: 1.08))
        _ = engine.process(frame: frame([touch(x: 0.94, y: 0.25, phase: .makeTouch)], time: 1.22))
        let secondLift = engine.process(frame: frame([], time: 1.30))
        XCTAssertFalse(secondLift.contains(.topRightDoubleTapped))
    }
}
