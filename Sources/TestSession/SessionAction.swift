// swiftlint:disable multiline_arguments
import Foundation

public struct RecordedElement: Sendable, Codable, Equatable {
    public let id: String?
    public let label: String?
    public let elementType: String?
    public let frame: RecordedRect?
    public let hitPoint: RecordedPoint?
    /// The selected state the device reported, `nil` when it reported none. An observation of it is
    /// not an assertion; only `assert_selected` becomes a check in a generated test.
    public let isSelected: Bool?

    public init(
        id: String?,
        label: String?,
        elementType: String? = nil,
        frame: RecordedRect?,
        hitPoint: RecordedPoint?,
        isSelected: Bool? = nil
    ) {
        self.id = id
        self.label = label
        self.elementType = elementType
        self.frame = frame
        self.hitPoint = hitPoint
        self.isSelected = isSelected
    }
}

public struct RecordedPoint: Sendable, Codable, Equatable {
    public let x: Double
    public let y: Double
    public init(x: Double, y: Double) {
        self.x = x; self.y = y
    }
}

public struct RecordedRect: Sendable, Codable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double
    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public func contains(_ point: RecordedPoint) -> Bool {
        point.x >= x && point.x <= x + width && point.y >= y && point.y <= y + height
    }
}

public struct RecordedGestureTarget: Sendable, Codable, Equatable {
    public enum Resolution: String, Sendable, Codable { case frameContainsPoint, nearestHitPoint }
    public let elementID: String?
    public let elementLabel: String?
    public let elementType: String?
    public let resolution: Resolution

    public init(
        elementID: String?,
        elementLabel: String?,
        elementType: String? = nil,
        resolution: Resolution
    ) {
        self.elementID = elementID
        self.elementLabel = elementLabel
        self.elementType = elementType
        self.resolution = resolution
    }
}

/// One recorded tool invocation inside a session. Arguments are already
/// redacted by the recorder — never store raw secrets here.
public struct SessionAction: Sendable, Codable, Equatable {
    /// Why an action was recorded. Only test steps and assertions normally become generated code;
    /// recording also captures the exploration needed to discover a stable flow.
    public enum Intent: String, Sendable, Codable {
        case testStep
        case assertion
        case diagnostic
        case recovery
        case failedProbe
    }

    public let timestamp: Date
    public let toolName: String
    public let arguments: [String: String]
    public let result: String
    public let isError: Bool
    public let intent: Intent
    public let observedElements: [RecordedElement]
    public let gestureTarget: RecordedGestureTarget?
    /// Versioned structured diagnostics linked to this action and its timestamp.
    public let diagnosticEvidence: DiagnosticEvidence?
    /// The type (amoo's `ElementType` vocabulary, such as `textField` or `button`) of the element the
    /// action resolved its selector to, so a flow authored by id still names its target by type.
    public let targetElementType: String?
    /// The same element's type in its toolkit's own vocabulary (the exact `XCUIElement.ElementType`
    /// name on iOS: `searchField` where `targetElementType` says `textField`), when the run reported it.
    public let targetToolkitType: String?

    public init(
        timestamp: Date,
        toolName: String,
        arguments: [String: String],
        result: String,
        isError: Bool,
        intent: Intent = .testStep,
        observedElements: [RecordedElement] = [],
        gestureTarget: RecordedGestureTarget? = nil,
        diagnosticEvidence: DiagnosticEvidence? = nil,
        targetElementType: String? = nil,
        targetToolkitType: String? = nil
    ) {
        self.timestamp = timestamp
        self.toolName = toolName
        self.arguments = arguments
        self.result = result
        self.isError = isError
        self.intent = intent
        self.observedElements = observedElements
        self.gestureTarget = gestureTarget
        self.diagnosticEvidence = diagnosticEvidence
        self.targetElementType = targetElementType
        self.targetToolkitType = targetToolkitType
    }

    private enum CodingKeys: String, CodingKey {
        case timestamp, toolName, arguments, result, isError, intent, observedElements, gestureTarget,
             diagnosticEvidence, targetElementType, targetToolkitType
    }

    /// Existing recordings predate intent classification. They preserve their former replayable
    /// behavior, while failed actions are still filtered by the compiler as a safety backstop.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        toolName = try container.decode(String.self, forKey: .toolName)
        arguments = try container.decode([String: String].self, forKey: .arguments)
        result = try container.decode(String.self, forKey: .result)
        isError = try container.decode(Bool.self, forKey: .isError)
        intent = try container.decodeIfPresent(Intent.self, forKey: .intent) ?? .testStep
        observedElements = try container.decodeIfPresent([RecordedElement].self, forKey: .observedElements) ?? []
        gestureTarget = try container.decodeIfPresent(RecordedGestureTarget.self, forKey: .gestureTarget)
        diagnosticEvidence = try container.decodeIfPresent(DiagnosticEvidence.self, forKey: .diagnosticEvidence)
        targetElementType = try container.decodeIfPresent(String.self, forKey: .targetElementType)
        targetToolkitType = try container.decodeIfPresent(String.self, forKey: .targetToolkitType)
    }

    public func recordingGestureTarget(_ target: RecordedGestureTarget) -> Self {
        Self(
            timestamp: timestamp,
            toolName: toolName,
            arguments: arguments,
            result: result,
            isError: isError,
            intent: intent,
            observedElements: observedElements,
            gestureTarget: target,
            diagnosticEvidence: diagnosticEvidence,
            targetElementType: targetElementType,
            targetToolkitType: targetToolkitType
        )
    }
}

public extension SessionAction {
    /// Applies the current session's secret set even to observations recorded before text entry.
    func redacted(using redactor: ArtifactRedactor) -> Self {
        Self(
            timestamp: timestamp, toolName: toolName,
            arguments: arguments.mapValues(redactor.redact), result: redactor.redact(result),
            isError: isError, intent: intent,
            observedElements: observedElements.map { element in
                RecordedElement(
                    id: element.id.map(redactor.redact), label: element.label.map(redactor.redact),
                    elementType: element.elementType, frame: element.frame, hitPoint: element.hitPoint,
                    isSelected: element.isSelected
                )
            },
            gestureTarget: gestureTarget.map { target in
                RecordedGestureTarget(
                    elementID: target.elementID.map(redactor.redact),
                    elementLabel: target.elementLabel.map(redactor.redact),
                    elementType: target.elementType, resolution: target.resolution
                )
            },
            diagnosticEvidence: diagnosticEvidence?.redacted(using: redactor),
            targetElementType: targetElementType,
            targetToolkitType: targetToolkitType
        )
    }
}

// swiftlint:enable multiline_arguments
