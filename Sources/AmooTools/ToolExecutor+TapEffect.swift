import AmooCore

extension DriverToolExecutor {
    /// What a tap without an expectation changed: whether the semantic snapshot moved, or why that could not
    /// be read, with the hierarchy read after the tap.
    func tapEffectOutcome(
        since before: ViewNode,
        context: TapOutcomeContext,
        driver: any PlatformDriver
    ) async -> TapEffectOutcome {
        do {
            let effect = try await tapEffect(since: before, check: context.effect, driver: driver, appID: context.appID)
            guard let changed = effect.changed else { return TapEffectOutcome(observed: effect.hierarchy) }
            let fields: [String: Value] = [
                "observable_change": .bool(changed),
                "semantic_change": .bool(changed),
                "visual_change": .string("unverified")
            ]
            let note = changed ? nil : "Semantic snapshot unchanged; visual effect and app postcondition unverified."
            return TapEffectOutcome(fields: fields, note: note, observed: effect.hierarchy)
        } catch {
            let fields: [String: Value] = [
                "semantic_change": .string("unverified"),
                "observation_error": .string(String(describing: error)),
                "companion_health": .string("unconfirmed"),
                "device_health": .string("unconfirmed")
            ]
            let note = "Tap dispatch completed; outcome observation failed. App postcondition unverified."
            return TapEffectOutcome(fields: fields, note: note)
        }
    }
}

/// What a tap without an expectation changed: its result fields, a note for the message, and the
/// hierarchy read after the tap.
struct TapEffectOutcome {
    var fields: [String: Value] = [:]
    var note: String?
    var observed: ViewNode?
}
