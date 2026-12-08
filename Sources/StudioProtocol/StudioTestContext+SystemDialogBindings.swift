import Foundation

public extension StudioTestContext {
    /// The harness's own code for answering system prompts and dialogs, for a flow that asked amoo to
    /// answer them (`dismiss_system_dialogs`). Each key names a helper amoo would otherwise paste; a bound
    /// helper is not pasted, and amoo's calls to it call the template instead. Decoded strictly: a key
    /// amoo does not know is an error rather than a binding that silently does nothing.
    struct SystemDialogBindings: Codable, Equatable, Sendable {
        /// iOS. A `Bool` expression that answers an Apple password prompt covering the app and returns
        /// whether it answered one. Optional placeholders: `{{onlyWhileItsServiceRuns}}` (`true` for the
        /// look before a hittability wait), `{{app}}`.
        public var answerSystemPasswordPrompt: String?
        /// iOS. A `Bool` expression that runs a wait and answers a prompt around it. `{{timeout}}` and
        /// `{{condition}}` are required; `{{condition}}` is a whole closure taking the time to wait,
        /// `{ element.waitForExistence(timeout: $0) }`. Optional: `{{lookFirst}}`, `{{app}}`.
        public var waitAnsweringSystemPrompt: String?
        /// Android. A call that runs one Espresso step and answers another app's "isn't responding"
        /// dialog around it, written with the step in a trailing lambda: `dialogs.answering { {{step}} }`.
        public var answeringSystemDialog: String?
        /// Android. A `Boolean` expression that presses Wait on another app's "isn't responding" dialog.
        public var answerSystemDialog: String?

        public init(
            answerSystemPasswordPrompt: String? = nil,
            waitAnsweringSystemPrompt: String? = nil,
            answeringSystemDialog: String? = nil,
            answerSystemDialog: String? = nil
        ) {
            self.answerSystemPasswordPrompt = answerSystemPasswordPrompt
            self.waitAnsweringSystemPrompt = waitAnsweringSystemPrompt
            self.answeringSystemDialog = answeringSystemDialog
            self.answerSystemDialog = answerSystemDialog
        }

        public init(from decoder: Decoder) throws {
            let known = Set(SystemDialogBindingKey.allCases.map(\.rawValue))
            let any = try decoder.container(keyedBy: AnyBindingKey.self)
            if let unknown = any.allKeys.map(\.stringValue).sorted().first(where: { !known.contains($0) }) {
                throw DecodingError.dataCorruptedError(
                    forKey: AnyBindingKey(stringValue: unknown),
                    in: any,
                    debugDescription: "systemDialogBindings has no key '\(unknown)'; it knows "
                        + SystemDialogBindingKey.allCases.map(\.rawValue).joined(separator: ", ") + "."
                )
            }
            let container = try decoder.container(keyedBy: SystemDialogBindingKey.self)
            answerSystemPasswordPrompt = try container.decodeIfPresent(String.self, forKey: .answerSystemPasswordPrompt)
            waitAnsweringSystemPrompt = try container.decodeIfPresent(String.self, forKey: .waitAnsweringSystemPrompt)
            answeringSystemDialog = try container.decodeIfPresent(String.self, forKey: .answeringSystemDialog)
            answerSystemDialog = try container.decodeIfPresent(String.self, forKey: .answerSystemDialog)
        }

        /// Why each template cannot be used as written, empty when all can.
        public var problems: [String] {
            var problems: [String] = []
            let all: [(String, String?)] = [
                ("answerSystemPasswordPrompt", answerSystemPasswordPrompt),
                ("waitAnsweringSystemPrompt", waitAnsweringSystemPrompt),
                ("answeringSystemDialog", answeringSystemDialog),
                ("answerSystemDialog", answerSystemDialog)
            ]
            for (key, template) in all {
                if let template, template.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problems.append("systemDialogBindings.\(key) is empty.")
                }
            }
            if let wait = waitAnsweringSystemPrompt, !wait.contains("{{condition}}") || !wait.contains("{{timeout}}") {
                problems.append(
                    "systemDialogBindings.waitAnsweringSystemPrompt needs {{timeout}} and {{condition}},"
                        + " or it drops the wait."
                )
            }
            if let wrapper = answeringSystemDialog,
               wrapper.range(of: #"\{\s*\{\{step\}\}\s*\}\s*$"#, options: .regularExpression) == nil {
                problems.append(
                    "systemDialogBindings.answeringSystemDialog must run the step in a trailing lambda,"
                        + " e.g. \"dialogs.answering { {{step}} }\"."
                )
            }
            return problems
        }
    }
}

/// The keys `systemDialogBindings` knows.
private enum SystemDialogBindingKey: String, CodingKey, CaseIterable {
    case answerSystemPasswordPrompt, waitAnsweringSystemPrompt, answeringSystemDialog, answerSystemDialog
}

/// Any key, to find one `systemDialogBindings` does not know.
private struct AnyBindingKey: CodingKey {
    let stringValue: String
    var intValue: Int? {
        nil
    }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue _: Int) {
        nil
    }
}
