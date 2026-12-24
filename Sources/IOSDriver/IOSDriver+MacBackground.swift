import AmooCore
import AmooLogging
import CompanionProtocol

public extension IOSDriver {
    /// A driver for this Mac's own desktop, delivering input as `input` says.
    static func mac(companion: any CompanionClient, input: MacInputMode) -> IOSDriver {
        IOSDriver(
            companion: companion,
            backend: MacHostBackend(activatesOnLaunch: input == .foreground),
            deviceID: MacHostBackend.deviceID,
            macBackground: input == .background ? SystemMacBackgroundInput() : nil
        )
    }
}

extension IOSDriver {
    /// Runs one step on the Mac: in the background when this driver has background input and the
    /// step can run there, else through the companion with the cursor put back afterwards.
    ///
    /// `background` is nil for a step with no background form (a drag, a double click). A step that
    /// runs in the foreground in background mode adds a ``DriverNotes`` warning naming why, since
    /// it moved the cursor and brought the app in front. An error from `background` ends the step
    /// without the foreground: part of it may have reached the app, and doing it again could repeat
    /// it.
    func macStep(
        _ name: String,
        background: ((any MacBackgroundInputting, String) async throws -> MacBackgroundResult)?,
        foreground: () async throws -> Void
    ) async throws {
        guard let input = macBackground else {
            return try await foreground()
        }
        let reason: String
        if let background {
            if let appID = await macBackgroundAppID() {
                switch try await background(input, appID) {
                case .done:
                    return
                case let .needsForeground(why):
                    reason = why
                }
            } else {
                reason = "no app is bound to the session"
            }
        } else {
            reason = "\(name) has no background form on a Mac"
        }
        DriverNotes
            .add("\(name) ran in the foreground, moving the cursor and bringing the app to the front: \(reason).")
        Self.macLogger.info(
            "Mac step in the foreground",
            context: "feature=macos-background action=\(name) reason=\(reason)"
        )
        let cursor = input.cursorLocation()
        do {
            try await foreground()
        } catch {
            cursor.map(input.moveCursor(to:))
            Self.macLogger.error(
                "Mac foreground step failed",
                error: error,
                context: "feature=macos-background action=\(name)"
            )
            throw error
        }
        cursor.map(input.moveCursor(to:))
    }

    /// The app background input addresses: the one this driver launched, else the companion's
    /// bound target. Never the frontmost app, which in background mode is the user's.
    func macBackgroundAppID() async -> String? {
        if let currentAppID, !currentAppID.isEmpty {
            return currentAppID
        }
        guard let target = try? await companion.currentApp().targetBundleID, !target.isEmpty else { return nil }
        return target
    }

    /// Presses the one element `selector` matches, where a click on it would land.
    func macBackgroundPress(
        _ selector: ElementSelector,
        appID: String,
        input: any MacBackgroundInputting
    ) async throws -> MacBackgroundResult {
        guard let point = try await macUniquePoint(of: selector, appID: appID) else {
            return .needsForeground(reason: "the selector does not match exactly one element")
        }
        return try await input.press(at: point, appID: appID)
    }

    /// Replaces the text of the one field `selector` matches.
    func macBackgroundSetText(
        _ selector: ElementSelector,
        text: String,
        appID: String,
        input: any MacBackgroundInputting
    ) async throws -> MacBackgroundResult {
        guard let point = try await macUniquePoint(of: selector, appID: appID) else {
            return .needsForeground(reason: "the selector does not match exactly one field")
        }
        return try await input.replaceText(at: point, with: text, appID: appID)
    }

    /// Where a click on the one element `selector` matches lands, or nil when it matches none or
    /// several: the companion then resolves it and reports why, as in the foreground.
    private func macUniquePoint(of selector: ElementSelector, appID: String) async throws -> Point? {
        let matches = try await companion.findElements(selector, appID: appID, candidateBundleIDs: [])
        guard matches.count == 1, let match = matches.first else { return nil }
        if let hitPoint = match.hitPoint {
            return hitPoint
        }
        return match.frame.map { Point(x: $0.x + $0.width / 2, y: $0.y + $0.height / 2) }
    }

    static var macLogger: AmooLogger {
        AmooLogger.forType(IOSDriver.self)
    }
}
