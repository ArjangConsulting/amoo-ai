import AmooLogging
import AmooTools
import Foundation
import TestSession

private let logger = AmooLogger.forType(FlowExtensionDescription.self)

/// What an extension says about itself and its steps in its `describe` reply; see
/// `docs/flow-extensions.md`. Properties amoo does not know are ignored, so later ones need no new
/// protocol version. A known one with the wrong shape refuses the whole reply.
struct FlowExtensionDescription: Equatable, Sendable {
    /// One step the extension offers.
    struct Step: Equatable, Sendable {
        var name: String
        /// For a person or agent writing a flow. Secret values are masked.
        var description: String
        var check: Check?
        /// Arguments that make the step's result depend on activity that is still going on.
        var needsSettleWhen: [String] = []
    }

    /// What a step asserts, for a check that later activity could turn from pass to fail.
    enum Check: Equatable, Sendable {
        /// Exactly as many as `argument` says, when that is a whole number.
        case exactCount(argument: String)
        /// That something did not happen.
        case absence
    }

    /// What the extension is for. Secret values are masked.
    var description: String
    var steps: [Step]

    /// Reads a `describe` reply of `amoo-ext-<prefix>`, masking `secrets` in its free text before
    /// anything can store, shorten or print it.
    init(reply: Value, prefix: String, secrets: ArtifactRedactor) throws {
        var reader = Reader(executable: "amoo-ext-\(prefix)", secrets: secrets)
        let fields = reply.objectValue ?? [:]
        reader.note(fields, known: Self.replyKeys)
        description = try reader.text(fields["description"], at: "description")
        guard let items = fields["steps"]?.arrayValue else {
            throw reader.refusal("steps", "must be a list of step objects")
        }
        steps = []
        for (index, item) in items.enumerated() {
            let step = try reader.step(item, at: "steps[\(index)]")
            guard self.step(named: step.name) == nil else {
                throw reader.refusal("steps[\(index)].name", "must differ from the name of every step before it")
            }
            steps.append(step)
        }
        logger.debug(
            "Read an extension's description",
            context: "prefix=\(prefix) steps=\(steps.count) checks=\(steps.count { $0.check != nil })"
                + " unknown=\(reader.unknown.sorted().joined(separator: ","))"
        )
    }

    func step(named name: String) -> Step? {
        steps.first { $0.name == name }
    }

    /// The offered steps on one line, for an error that names one the extension does not offer.
    var offered: String {
        steps.sorted { $0.name < $1.name }.map { "\($0.name) (\($0.summary))" }.joined(separator: ", ")
    }

    private static let replyKeys: Set = [
        "protocol", "description", "steps", "ok", "message", "result", "state", "vars", "launch_environment"
    ]
}

extension FlowExtensionDescription.Step {
    /// How much of a description a list of steps shows.
    static let summaryLength = 120

    /// The description on one line, shortened to ``summaryLength``.
    var summary: String {
        let line = description.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > Self.summaryLength ? line.prefix(Self.summaryLength) + "…" : line
    }
}

/// Reads the parts of a `describe` reply, collecting the property names amoo does not know. A refusal
/// names where the problem is and never quotes the value there.
private struct Reader {
    var executable: String
    var secrets: ArtifactRedactor
    var unknown: Set<String> = []

    /// Records the names in `fields` amoo does not know. `x_` names are the extension's own.
    mutating func note(_ fields: [String: Value], known: Set<String>) {
        unknown.formUnion(fields.keys.filter { !known.contains($0) && !$0.hasPrefix("x_") }.map(secrets.redact))
    }

    mutating func step(_ value: Value, at path: String) throws -> FlowExtensionDescription.Step {
        guard let fields = value.objectValue else {
            throw refusal(path, "must be an object with \"name\" and \"description\"")
        }
        note(fields, known: ["name", "description", "check", "needs_settle_when"])
        return try FlowExtensionDescription.Step(
            name: name(fields["name"], at: "\(path).name"),
            description: text(fields["description"], at: "\(path).description"),
            check: check(fields["check"], at: "\(path).check"),
            needsSettleWhen: names(fields["needs_settle_when"], at: "\(path).needs_settle_when")
        )
    }

    func text(_ value: Value?, at path: String) throws -> String {
        let text = secrets.redact(value?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw refusal(path, "must be a text that is not empty") }
        return text
    }

    func refusal(_ path: String, _ problem: String) -> FlowExtensionError {
        .invalidDescription(executable: executable, path: path, problem: problem)
    }

    /// `nil` without a check, and for a kind a later amoo knows.
    private mutating func check(_ value: Value?, at path: String) throws -> FlowExtensionDescription.Check? {
        guard let value else { return nil }
        guard let fields = value.objectValue else { throw refusal(path, "must be an object with \"kind\"") }
        note(fields, known: ["kind", "argument"])
        switch try name(fields["kind"], at: "\(path).kind") {
        case "exact_count":
            return try .exactCount(argument: name(fields["argument"], at: "\(path).argument"))
        case "absence":
            return .absence
        default:
            unknown.insert("check.kind")
            return nil
        }
    }

    private func names(_ value: Value?, at path: String) throws -> [String] {
        guard let value else { return [] }
        guard let items = value.arrayValue else { throw refusal(path, "must be a list of argument names") }
        return try items.enumerated().map { try name($1, at: "\(path)[\($0)]") }
    }

    private func name(_ value: Value?, at path: String) throws -> String {
        guard let name = value?.stringValue, FlowExtensionTool.isName(name) else {
            throw refusal(path, "must be a name: lowercase ASCII letters, digits and _, starting with a letter")
        }
        return name
    }
}

/// Asks one flow extension to describe itself, for a command that runs no flow.
protocol FlowExtensionDescribing {
    func describe(prefix: String, run: FlowExtensionRun, secrets: ArtifactRedactor) throws -> FlowExtensionDescription
}

/// Runs the extension program and waits for its description.
struct ProcessFlowExtensionDescriber: FlowExtensionDescribing {
    var environment: [String: String] = ProcessInfo.processInfo.environment
    var timeout = FlowExtensionSession.defaultTimeout

    func describe(prefix: String, run: FlowExtensionRun, secrets: ArtifactRedactor) throws -> FlowExtensionDescription {
        let request = Value.object([
            "protocol": .int(flowExtensionProtocolVersion),
            "protocols": .array(flowExtensionSupportedProtocols.map(Value.int)),
            "verb": .string("describe"), "run": run.value, "state": .null
        ])
        let reply = try ProcessFlowExtensionInvoker(environment: environment, secrets: secrets).reply(
            prefix: prefix,
            verb: "describe",
            request: request,
            protocols: flowExtensionSupportedProtocols,
            timeout: timeout
        )
        return try FlowExtensionDescription(reply: reply, prefix: prefix, secrets: secrets)
    }
}
