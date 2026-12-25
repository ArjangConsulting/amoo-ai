import StudioProtocol

extension XCUITestEmitter {
    /// What a tap is sent to: the element, or the point in it the step asks for.
    static func positioned(_ variable: String, _ operation: StudioToolOperation) throws -> String {
        let x = operation.arguments["position_x"], y = operation.arguments["position_y"]
        guard x != nil || y != nil else { return variable }
        guard let x = x.flatMap(Double.init), let y = y.flatMap(Double.init) else {
            throw TestCodeGeneratorError.invalidArgument(
                tool: operation.tool, argument: "position_x", value: "\(x ?? "none"), \(y ?? "none")"
            )
        }
        return "\(variable).coordinate(withNormalizedOffset: CGVector(dx: \(x), dy: \(y)))"
    }
}
