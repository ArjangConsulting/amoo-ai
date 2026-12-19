import AmooCore
import AmooLogging
import Foundation
import ProcessRunner

/// Turns `devicectl device info displays --json-output` into a ``PostureObservation``.
///
/// A foldable iPhone has two integrated displays: a smaller cover display and a larger inner one.
/// Only which of them is active is decided on; backlight and orientation are recorded as evidence.
/// A field this build does not find is never read as `false`, because a one-display device omits
/// `active` altogether.
///
/// `active` names the display of the last layout the device published, and after some Open to
/// Closed transitions no new layout is published, so a closed device can keep reporting its inner
/// display active. An active cover display therefore means closed, but an active inner display rules
/// nothing out. On a simulator ``IOSHingeLog`` decides and this read is only supporting evidence.
enum IOSDisplayPosture {
    static let source = "devicectl_displays"

    /// Which display a decoded read named active.
    enum ActiveDisplay: Equatable {
        /// The cover display is active and the inner one is not: what a closed device reports.
        case cover
        /// The inner display is active and the cover one is not: open, or closed with a stale layout.
        case inner
    }

    /// The display `observation` (from this type) found active, or `nil` when the read failed or
    /// named both or neither.
    static func activeDisplay(in observation: PostureObservation) -> ActiveDisplay? {
        switch (observation.evidence["cover_display_active"], observation.evidence["inner_display_active"]) {
        case ("true", "false"): .cover
        case ("false", "true"): .inner
        default: nil
        }
    }

    /// Longest error text kept as evidence.
    static let maxErrorLength = 200

    private struct Display {
        let active: Bool?
        let backlight: String?
        let name: String
        let width: Double
        let height: Double

        var area: Double {
            width * height
        }

        var summary: String {
            "\(name) \(Int(width))x\(Int(height))"
        }
    }

    /// The observation `json` supports. Throws `unsupportedCapability` only for a device with a
    /// single display, which has no hinge posture.
    static func observation(json: String) throws -> PostureObservation {
        guard let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return failed(["error": "devicectl returned output that is not a JSON object"])
        }
        let outcome = (root["info"] as? [String: Any])?["outcome"] as? String
        guard outcome == "success" else {
            let message = localizedDescription(in: root["error"])
                ?? "devicectl reported outcome '\(outcome ?? "missing")'"
            return failed(["error": truncated(message)])
        }
        guard let result = root["result"] as? [String: Any], let entries = result["displays"] as? [Any] else {
            return failed(["error": "devicectl's result has no displays list"])
        }
        let integrated = entries.compactMap { $0 as? [String: Any] }.filter { entry in
            (entry["type"] as? [String: Any])?["integrated"] != nil
        }
        if integrated.count == 1 {
            throw AmooError.unsupportedCapability(
                key: "device.posture", reason: "This device has one display, so it has no hinge posture."
            )
        }
        let displays = integrated.compactMap(display).sorted { $0.area < $1.area }
        let layout: String? = if integrated.count != 2 {
            "\(integrated.count) integrated displays"
        } else if displays.count != 2 {
            "2 integrated displays, a native size missing"
        } else if displays[0].area == displays[1].area {
            "2 integrated displays of equal size"
        } else {
            nil
        }
        if let layout {
            return failed(["display_count": String(integrated.count), "layout": layout])
        }
        return decide(cover: displays[0], inner: displays[1])
    }

    /// Reads `device`'s displays through devicectl. A failed or timed-out read is an observation
    /// that rules nothing out, not an error; only a one-display device throws.
    static func read(device: String, devicectl: any DeviceCtlRunning) async throws -> PostureObservation {
        let json: String
        do {
            json = try await devicectl.displayInfo(device: device)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            AmooLogger.forType(Self.self).error(
                "Display read failed", error: error, context: "action=posture device=\(device) source=\(source)"
            )
            return observation(readError: error)
        }
        return try observation(json: json)
    }

    /// The observation for a read whose process failed or timed out: nothing is ruled out.
    static func observation(readError error: any Error) -> PostureObservation {
        let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return failed(["error": truncated(message)])
    }

    private static func decide(cover: Display, inner: Display) -> PostureObservation {
        let evidence: [String: String] = [
            "display_count": "2",
            "cover_display": cover.summary,
            "inner_display": inner.summary,
            "cover_display_active": cover.active.map(String.init) ?? "missing",
            "inner_display_active": inner.active.map(String.init) ?? "missing",
            "cover_backlight": cover.backlight ?? "missing",
            "inner_backlight": inner.backlight ?? "missing"
        ]
        guard let coverActive = cover.active, let innerActive = inner.active else {
            return failed(evidence.merging(["active_state": "missing"]) { _, new in new })
        }
        switch (coverActive, innerActive) {
        case (true, false):
            return .determined(.closed, source: source, evidence: evidence)
        case (false, true):
            return .undetermined(.indistinguishable, source: source, evidence: evidence)
        default:
            return .undetermined(.transitional, source: source, evidence: evidence)
        }
    }

    private static func display(_ entry: [String: Any]) -> Display? {
        guard let size = entry["nativeSize"] as? [Any], size.count == 2,
              let width = number(size[0]), let height = number(size[1]), width > 0, height > 0
        else { return nil }
        return Display(
            active: entry["active"] as? Bool,
            backlight: entry["backlightState"] as? String,
            name: entry["name"] as? String ?? "display",
            width: width,
            height: height
        )
    }

    private static func number(_ value: Any) -> Double? {
        if let value = value as? Double {
            return value
        }
        return (value as? Int).map(Double.init)
    }

    /// devicectl writes `NSLocalizedDescription` either as a string or as `{"string": …}`.
    private static func localizedDescription(in error: Any?) -> String? {
        guard let error = error as? [String: Any] else { return nil }
        let userInfo = error["userInfo"] as? [String: Any] ?? error
        let value = userInfo["NSLocalizedDescription"]
        return value as? String ?? (value as? [String: Any])?["string"] as? String
    }

    private static func failed(_ evidence: [String: String]) -> PostureObservation {
        .undetermined(.readFailed, source: source, evidence: evidence)
    }

    private static func truncated(_ message: String) -> String {
        let flat = message.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return flat.count > maxErrorLength ? String(flat.prefix(maxErrorLength - 1)) + "…" : flat
    }
}
