import AmooCore

/// Touch, gesture, text and key input. Each goes to the companion, except on a Mac driven with
/// background input, where ``macStep(_:background:foreground:)`` sends what it can from the host.
public extension IOSDriver {
    // MARK: - Touch Actions

    func tap(at point: Point) async throws {
        try await macStep(
            "tap",
            background: { input, appID in try await input.press(at: point, appID: appID) },
            foreground: { try await companion.tap(at: point) }
        )
    }

    func doubleTap(at point: Point) async throws {
        try await macStep("double_tap", background: nil) {
            try await companion.doubleTap(at: point)
        }
    }

    func longPress(at point: Point, duration: Duration) async throws {
        try await macStep("long_press", background: nil) {
            try await companion.longPress(at: point, duration: duration)
        }
    }

    func tapElement(_ selector: ElementSelector) async throws {
        let context = try await appQueryContext()
        try await macStep(
            "tap_element",
            background: { input, appID in try await self.macBackgroundPress(selector, appID: appID, input: input) },
            foreground: {
                try await companion.tapElement(
                    selector,
                    appID: context.appID,
                    candidateBundleIDs: context.candidateBundleIDs
                )
            }
        )
    }

    func tapElement(_ selector: ElementSelector, appID: String?) async throws {
        guard let appID, !appID.isEmpty else { return try await tapElement(selector) }
        try await macStep(
            "tap_element",
            background: { input, _ in try await self.macBackgroundPress(selector, appID: appID, input: input) },
            foreground: { try await companion.tapElement(selector, appID: appID, candidateBundleIDs: []) }
        )
    }

    // MARK: - Gesture Actions

    func swipe(from: Point, to: Point, duration: Duration) async throws {
        try await macStep("swipe", background: nil) {
            try await companion.swipe(from: from, to: to, duration: duration)
        }
    }

    func swipe(direction: Direction, distance: Double, duration: Duration) async throws {
        try await macStep("swipe_in_direction", background: nil) {
            try await companion.swipeInDirection(direction, distance: distance, duration: duration, element: nil)
        }
    }

    func swipe(
        direction: Direction,
        distance: Double,
        duration: Duration,
        element: ElementSelector?
    ) async throws {
        try await macStep("swipe_in_direction", background: nil) {
            try await companion.swipeInDirection(direction, distance: distance, duration: duration, element: element)
        }
    }

    func scroll(direction: Direction, distance: Double) async throws {
        try await macStep("scroll", background: nil) {
            try await companion.scroll(direction: direction, distance: distance)
        }
    }

    func drag(from: Point, to: Point, duration: Duration, holdDuration: Duration) async throws {
        try await macStep("drag", background: nil) {
            try await companion.drag(from: from, to: to, duration: duration, holdDuration: holdDuration)
        }
    }

    func pinch(center: Point, scale: Double, velocity: Double, bounds: Rect?) async throws {
        try await companion.pinch(center: center, scale: scale, velocity: velocity, bounds: bounds)
    }

    // MARK: - Text Actions

    func typeText(_ text: String) async throws {
        try await macStep(
            "type_text",
            background: { input, appID in try await input.typeText(text, appID: appID) },
            foreground: { try await companion.typeText(text) }
        )
    }

    func clearText(characterCount: Int?) async throws {
        try await macStep(
            "clear_text",
            background: { input, appID in try await input.clearText(characterCount: characterCount, appID: appID) },
            foreground: { try await companion.clearText(characterCount: characterCount) }
        )
    }

    func setText(_ selector: ElementSelector, text: String, appID: String?) async throws {
        guard let appID else { return try await setText(selector, text: text) }
        try await macStep(
            "set_text",
            background: { input, _ in
                try await self.macBackgroundSetText(selector, text: text, appID: appID, input: input)
            },
            foreground: {
                try await companion.setText(selector, text: text, appID: appID, candidateBundleIDs: [])
            }
        )
    }

    func setText(_ selector: ElementSelector, text: String) async throws {
        let focusSelector = try await resolvedTextFieldSelector(selector)
        let context = try await appQueryContext()
        try await macStep(
            "set_text",
            background: { input, appID in
                try await self.macBackgroundSetText(focusSelector, text: text, appID: appID, input: input)
            },
            foreground: {
                try await companion.setText(
                    focusSelector,
                    text: text,
                    appID: context.appID,
                    candidateBundleIDs: context.candidateBundleIDs
                )
            }
        )
    }

    func pressKey(_ key: KeyboardKey, modifiers: Set<KeyModifier>) async throws {
        try await macStep(
            "press_key",
            background: { input, appID in try await input.pressKey(key, modifiers: modifiers, appID: appID) },
            foreground: { try await companion.pressKey(key, modifiers: modifiers) }
        )
    }
}
