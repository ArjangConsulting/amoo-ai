import StudioProtocol

/// The Android emitters tap an element's centre, so they refuse a step that asks for another point in it
/// rather than tap somewhere else than the flow did.
enum AndroidTapPosition {
    static func refuse(_ operation: StudioToolOperation) throws {
        guard operation.arguments["position_x"] != nil || operation.arguments["position_y"] != nil else { return }
        throw TestCodeGeneratorError.invalidArgument(
            tool: operation.tool,
            argument: "position_x",
            value: "Android test generation cannot tap a position in an element"
        )
    }
}
