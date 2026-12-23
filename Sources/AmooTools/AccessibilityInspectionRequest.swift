import AmooCore
import Foundation

/// The arguments of `audit_accessibility_native`, `test_voiceover`, `test_talkback` and
/// `assert_talkback_speech`, checked without a device.
struct AccessibilityInspectionRequest {
    let appID: String
    let operation: String
    /// The audit categories the call names; `nil` takes the platform's own.
    let categories: [String]?
    let speech: [AccessibilitySpeechExpectation]
    let steps: Int
    let direction: String
    let phases: [VoiceOverPhase]

    init(tool: String, arguments: [String: String]) throws {
        appID = try Self.requiredAppID(arguments)
        operation = switch tool {
        case "test_talkback", "assert_talkback_speech": "talkBack"
        case "test_voiceover": "voiceOver"
        default: "nativeAudit"
        }
        categories = arguments["categories"].map {
            $0.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
        }
        speech = try tool == "assert_talkback_speech" ? Self.speech(arguments["speech"]) : []
        if let raw = arguments["steps"] {
            guard let count = Int(raw) else {
                throw ToolExecutionError(code: "invalid_argument", message: "steps must be an integer")
            }
            steps = count
        } else {
            steps = speech.isEmpty ? 5 : speech.count
        }
        if tool == "assert_talkback_speech" {
            try AccessibilityInspectionOptions.validateSpeech(speech, steps: steps)
        }
        direction = arguments["direction"] ?? "forward"
        try AccessibilityInspectionOptions.validate(
            operation: operation,
            categories: categories ?? AccessibilityInspectionOptions.auditCategories.sorted(),
            steps: steps,
            direction: direction
        )
        phases = try Self.phases(arguments, operation: operation)
    }

    /// The `app_id` an accessibility tool inspects; an empty one names no app.
    static func requiredAppID(_ arguments: [String: String]) throws -> String {
        guard let appID = arguments["app_id"], !appID.isEmpty else {
            throw ToolExecutionError(code: "invalid_argument", message: "Requires app_id")
        }
        return appID
    }

    private static func speech(_ raw: String?) throws -> [AccessibilitySpeechExpectation] {
        guard let raw,
              let decoded = try? JSONDecoder().decode([AccessibilitySpeechExpectation].self, from: Data(raw.utf8))
        else {
            throw ToolExecutionError(code: "invalid_argument", message: "speech requires a JSON expectation array")
        }
        return decoded
    }

    private static func phases(_ arguments: [String: String], operation: String) throws -> [VoiceOverPhase] {
        guard let raw = arguments["phases"] else { return [] }
        guard operation == "voiceOver", arguments["steps"] == nil, arguments["direction"] == nil,
              let decoded = try? JSONDecoder().decode([VoiceOverPhase].self, from: Data(raw.utf8)) else {
            throw ToolExecutionError(
                code: "invalid_argument",
                message: "phases requires a VoiceOver JSON array; omit steps and direction when providing phases"
            )
        }
        try VoiceOverPhase.validate(decoded)
        return decoded
    }
}
