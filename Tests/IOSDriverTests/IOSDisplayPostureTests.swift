import AmooCore
import Foundation
@testable import IOSDriver
import ProcessRunner
import XCTest

/// The `devicectl device info displays` parser. Each row of its decision table is pinned here,
/// because a wrong default is a false "closed".
final class IOSDisplayPostureTests: XCTestCase {
    func testRecordedClosedFoldableIsClosed() throws {
        let observation = try IOSDisplayPosture.observation(json: Self.recordedClosed)
        XCTAssertEqual(observation.known, .closed)
        XCTAssertNil(observation.indeterminacy)
        XCTAssertEqual(observation.source, "devicectl_displays")
        XCTAssertFalse(observation.settable)
        XCTAssertEqual(observation.evidence["cover_display"], "LCD 1398x2034")
        XCTAssertEqual(observation.evidence["inner_display"], "LCD-1 2007x2853")
        XCTAssertEqual(observation.evidence["cover_display_active"], "true")
        XCTAssertEqual(observation.evidence["inner_display_active"], "false")
        XCTAssertEqual(observation.evidence["inner_backlight"], "off")
        XCTAssertEqual(observation.evidence["display_count"], "2")
    }

    /// A closed device can keep reporting its inner display active when no new layout was
    /// published, so an active inner display must not rule out closed.
    func testInnerDisplayActiveRulesNothingOut() throws {
        let observation = try IOSDisplayPosture.observation(json: Self.foldable(cover: false, inner: true))
        XCTAssertNil(observation.known)
        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .indistinguishable)
        XCTAssertFalse(try XCTUnwrap(observation.indeterminacy).isTransient)
        XCTAssertEqual(IOSDisplayPosture.activeDisplay(in: observation), .inner)
    }

    func testCoverAndInnerAreDecidedBySizeNotListOrder() throws {
        let observation = try IOSDisplayPosture.observation(
            json: Self.foldable(cover: true, inner: false, innerFirst: true)
        )
        XCTAssertEqual(observation.known, .closed)
        XCTAssertEqual(observation.evidence["inner_display"], "LCD-1 2007x2853")
    }

    func testBothOrNeitherActiveIsTransitionalAndRulesNothingOut() throws {
        for (cover, inner) in [(true, true), (false, false)] {
            let observation = try IOSDisplayPosture.observation(json: Self.foldable(cover: cover, inner: inner))
            XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases), "\(cover) \(inner)")
            XCTAssertEqual(observation.indeterminacy, .transitional)
            XCTAssertTrue(try XCTUnwrap(observation.indeterminacy).isTransient)
        }
    }

    func testMissingActiveKeyIsNeverReadAsFalse() throws {
        for (cover, inner) in [(true, nil), (nil, false), (nil, nil)] as [(Bool?, Bool?)] {
            let observation = try IOSDisplayPosture.observation(json: Self.foldable(cover: cover, inner: inner))
            XCTAssertNil(observation.known, "\(String(describing: cover)) \(String(describing: inner))")
            XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
            XCTAssertEqual(observation.indeterminacy, .readFailed)
            XCTAssertEqual(observation.evidence["active_state"], "missing")
        }
    }

    func testSingleDisplayHasNoPosture() {
        XCTAssertThrowsError(try IOSDisplayPosture.observation(json: Self.singleDisplay)) { error in
            guard case let AmooError.unsupportedCapability(key, reason) = error else {
                return XCTFail("Expected unsupportedCapability, got \(error)")
            }
            XCTAssertEqual(key, "device.posture")
            XCTAssertTrue(reason.contains("one display"), reason)
        }
    }

    func testFailedOutcomeKeepsDevicectlsMessage() throws {
        let observation = try IOSDisplayPosture.observation(json: Self.unknownDevice)
        XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases))
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        XCTAssertEqual(
            observation.evidence["error"],
            "The specified device was not found. (Name: 00000000-0000-0000-0000-000000000000)"
        )
    }

    func testMalformedOrIncompleteJSONRulesNothingOut() throws {
        for json in [
            "", "not json {", "[]", #"{"info":{"outcome":"success"}}"#,
            #"{"info":{"outcome":"success"},"result":{"displays":{}}}"#,
            #"{"result":{"displays":[]}}"#
        ] {
            let observation = try IOSDisplayPosture.observation(json: json)
            XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases), json)
            XCTAssertEqual(observation.indeterminacy, .readFailed, json)
            XCTAssertNotNil(observation.evidence["error"], json)
        }
    }

    func testUnexpectedLayoutsRuleNothingOut() throws {
        let cases: [(String, String)] = [
            (Self.wrap([]), "0 integrated displays"),
            (Self.wrap([
                Self.display(1, true, 1398, 2034),
                Self.display(2, false, 2007, 2853),
                Self.display(3, false, 1000, 1000)
            ]), "3 integrated displays"),
            (
                Self.wrap([Self.display(1, true, 1398, 2034), Self.display(2, false, 2034, 1398)]),
                "2 integrated displays of equal size"
            ),
            (
                Self.wrap([Self.display(1, true, 1398, 2034), Self.display(2, false, nil, nil)]),
                "2 integrated displays, a native size missing"
            )
        ]
        for (json, layout) in cases {
            let observation = try IOSDisplayPosture.observation(json: json)
            XCTAssertEqual(observation.candidates, Set(DevicePosture.allCases), layout)
            XCTAssertEqual(observation.indeterminacy, .readFailed, layout)
            XCTAssertEqual(observation.evidence["layout"], layout)
        }
    }

    func testNonIntegratedDisplaysAreIgnored() throws {
        let external = #"{"active": true, "name": "External", "nativeSize": [3840, 2160], "type": {"external": {}}}"#
        let json = Self.wrap([Self.display(1, true, 1398, 2034), Self.display(3, false, 2007, 2853), external])
        XCTAssertEqual(try IOSDisplayPosture.observation(json: json).known, .closed)
    }

    func testReadErrorIsTruncatedEvidence() throws {
        let stderr = "ERROR: " + String(repeating: "x", count: 400) + "\nsecond line"
        let error = ProcessRunnerError.nonZeroExit(command: "xcrun devicectl", exitCode: 1, stderr: stderr)
        let observation = IOSDisplayPosture.observation(readError: error)
        XCTAssertEqual(observation.indeterminacy, .readFailed)
        let message = try XCTUnwrap(observation.evidence["error"])
        XCTAssertEqual(message.count, IOSDisplayPosture.maxErrorLength)
        XCTAssertTrue(message.hasPrefix("Command failed (exit 1)"), message)
        XCTAssertFalse(message.contains("\n"))
    }

    // MARK: - Fixtures

    /// `devicectl device info displays --json-output -` on a closed foldable simulator, trimmed.
    static let recordedClosed = """
    { "info": { "outcome": "success", "jsonVersion": 6 },
      "result": {
        "backlightState": "activeOn",
        "displays": [
          { "active": true,  "backlightState": "activeOn", "displayId": 1, "name": "LCD",
            "nativeSize": [1398, 2034], "primary": true,  "currentOrientation": "rot0",
            "type": { "integrated": {} } },
          { "active": false, "backlightState": "off",      "displayId": 3, "name": "LCD-1",
            "nativeSize": [2007, 2853], "primary": false, "currentOrientation": "rot90",
            "type": { "integrated": {} } } ],
        "orientation": { "currentDeviceNonFlatOrientation": "portrait",
                         "currentDeviceOrientation": "portrait", "currentDeviceOrientationLocked": false } } }
    """

    /// A one-display simulator: one entry, and no `active` key at all.
    static let singleDisplay = """
    { "info": { "outcome": "success", "jsonVersion": 6 },
      "result": { "backlightState": "activeOn",
        "displays": [ { "backlightState": "activeOn", "displayId": 1, "name": "LCD",
          "nativeSize": [1206, 2622], "primary": true, "currentOrientation": "rot0",
          "type": { "integrated": {} } } ] } }
    """

    /// devicectl's answer, on stdout, for a device it does not know.
    static let unknownDevice = """
    { "error": { "code": 1000, "domain": "com.apple.dt.CoreDeviceError",
        "userInfo": {
          "DeviceName": { "string": "00000000-0000-0000-0000-000000000000" },
          "NSLocalizedDescription": {
            "string": "The specified device was not found. (Name: 00000000-0000-0000-0000-000000000000)" } } },
      "errorSignature": "(com.apple.dt.CoreDeviceError 1000)",
      "info": { "commandType": "devicectl.device.info.displays", "jsonVersion": 6, "outcome": "failed" } }
    """

    static func foldable(cover: Bool?, inner: Bool?, innerFirst: Bool = false) -> String {
        let coverEntry = display(1, cover, 1398, 2034, name: "LCD")
        let innerEntry = display(3, inner, 2007, 2853, name: "LCD-1")
        return wrap(innerFirst ? [innerEntry, coverEntry] : [coverEntry, innerEntry])
    }

    static func display(
        _ id: Int, _ active: Bool?, _ width: Int?, _ height: Int?, name: String = "LCD"
    ) -> String {
        var fields = [#""displayId": \#(id)"#, #""name": "\#(name)""#, #""type": {"integrated": {}}"#]
        if let active {
            fields.append(#""active": \#(active)"#)
            fields.append(#""backlightState": "\#(active ? "activeOn" : "off")""#)
        }
        if let width, let height {
            fields.append(#""nativeSize": [\#(width), \#(height)]"#)
        }
        return "{" + fields.joined(separator: ", ") + "}"
    }

    static func wrap(_ displays: [String]) -> String {
        #"{"info": {"outcome": "success", "jsonVersion": 6}, "result": {"displays": ["#
            + displays.joined(separator: ", ") + "]}}"
    }
}
