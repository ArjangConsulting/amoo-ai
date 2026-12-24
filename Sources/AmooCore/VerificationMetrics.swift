import Foundation

/// Measured host output and wall-clock costs, without estimates of model tokens.
public struct VerificationMetrics: Codable, Sendable, Equatable {
    public var clientCalls = 0
    public var operations = 0
    public var responseBytes = 0
    public var imageBytes = 0
    public var evidenceImageBytes = 0
    public var imageDimensions: [String] = []
    public var setupMilliseconds = 0
    public var recoveryMilliseconds = 0

    public init() {}
}
