import AmooCore
import Foundation
import StudioProtocol
import TestCodeGenerator

public enum GenerateCommandParseError: Error, CustomStringConvertible {
    case usage
    case missingValue(flag: String)
    case unexpectedArgument(String)
    case invalidValue(flag: String, value: String, allowed: [String])
    case invalidAssignment(flag: String, value: String)

    public var description: String {
        switch self {
        case .usage:
            renderGenerateHelp()
        case let .missingValue(flag):
            "Missing value for \(flag)."
        case let .unexpectedArgument(arg):
            "Unexpected argument '\(arg)'."
        case let .invalidValue(flag, value, allowed):
            "Invalid value '\(value)' for \(flag). Expected one of: \(allowed.joined(separator: ", "))."
        case let .invalidAssignment(flag, value):
            "\(flag) expects name=value, got '\(value)'."
        }
    }
}

func renderGenerateHelp() -> String {
    """
    Usage: amoo generate test --plan <path-to-authored-test.json> [--out <directory>]
                             [--context <amoo.md|test-context.json>]
                             [--ui-toolkit <view|compose>] [--test-name <name>] [--allow-incomplete]
                             [--var name=value]...

      Emits a skeleton test. Review the compiled-plan warnings and finalize it against your
      project's conventions — identifier catalog, naming, test tier, dropped assertions — before
      committing.

      --plan              Path to the authored/compiled test JSON.
      --out               Directory to write the generated file into. Prints to stdout if omitted.
                          A Kotlin test written below src/<set>/kotlin (or java) declares that
                          folder's package unless the test context sets kotlinPackage.
      --context           App-owned JSON or Markdown profile with a fenced amoo-context JSON block.
                          Overrides testContext embedded in the plan. Prose-only Markdown is invalid.
      --ui-toolkit        Override the plan's UI toolkit (defaults to its requirement, then view).
      --test-name         Override the recorded/semantic test name; sanitized for generated code.
      --allow-incomplete  Generate even though the plan records steps that could not be compiled.
                          Without this, generation stops with exit code 65 rather than emitting a
                          test missing steps.
      --var               Override one of the plan's flow `vars` for flow extensions' `emit`, as
                          `amoo flow --var` does for `flow_start`. Repeatable.

    To get a plan without recording a session, see `amoo generate plan --help`
    (`--report` recompiles a recorded report.json; `--from-flow` compiles a hand-written flow).
    """
}

public struct GenerateTestOptions: Sendable, Equatable {
    public var planPath: String
    public var outputDirectory: String?
    public var allowIncomplete: Bool
    public var uiToolkit: UIToolkit?
    public var contextPath: String?
    public var testName: String?
    /// `--var` overrides of the plan's flow `vars`, sent to flow extensions' `emit`.
    public var variables: [String: String] = [:]

    public init(
        planPath: String,
        outputDirectory: String?,
        allowIncomplete: Bool = false,
        uiToolkit: UIToolkit? = nil,
        contextPath: String? = nil,
        testName: String? = nil
    ) {
        self.planPath = planPath
        self.outputDirectory = outputDirectory
        self.allowIncomplete = allowIncomplete
        self.uiToolkit = uiToolkit
        self.contextPath = contextPath
        self.testName = testName
    }
}

private func parseUIToolkit(flag: String, value: String) throws -> UIToolkit {
    guard let parsed = UIToolkit(rawValue: value.lowercased()) else {
        throw GenerateCommandParseError.invalidValue(
            flag: flag,
            value: value,
            allowed: UIToolkit.allCases.map(\.rawValue)
        )
    }
    return parsed
}

public func parseGenerateTestOptions(args: [String]) throws -> GenerateTestOptions {
    guard !args.isEmpty else { throw GenerateCommandParseError.usage }

    let parsed = try parseGenerateArguments(args)
    guard let planPath = parsed.planPath else { throw GenerateCommandParseError.missingValue(flag: "--plan") }
    var options = GenerateTestOptions(
        planPath: planPath,
        outputDirectory: parsed.outputDirectory,
        allowIncomplete: parsed.allowIncomplete,
        uiToolkit: parsed.uiToolkit,
        contextPath: parsed.contextPath,
        testName: parsed.testName
    )
    options.variables = parsed.variables
    return options
}

private struct ParsedGenerateArguments {
    var planPath: String?
    var outputDirectory: String?
    var allowIncomplete = false
    var uiToolkit: UIToolkit?
    var contextPath: String?
    var testName: String?
    var variables: [String: String] = [:]
}

/// `name=value` split at the first `=`; the value may itself contain `=`.
private func parseAssignment(flag: String, value: String) throws -> (name: String, value: String) {
    guard let equals = value.firstIndex(of: "="), equals != value.startIndex else {
        throw GenerateCommandParseError.invalidAssignment(flag: flag, value: value)
    }
    return (String(value[..<equals]), String(value[value.index(after: equals)...]))
}

// swiftlint:disable:next cyclomatic_complexity - one flat case per flag.
private func parseGenerateArguments(_ args: [String]) throws -> ParsedGenerateArguments {
    var planPath: String?
    var outputDirectory: String?
    var allowIncomplete = false
    var uiToolkit: UIToolkit?
    var contextPath: String?
    var testName: String?
    var variables: [String: String] = [:]
    var index = 0

    while index < args.count {
        let flag = args[index]
        guard flag.hasPrefix("--") else { throw GenerateCommandParseError.unexpectedArgument(flag) }

        // Valueless flags are handled before the value lookup so they don't consume the next argument.
        if flag == "--allow-incomplete" {
            allowIncomplete = true
            index += 1
            continue
        }

        let valueIndex = index + 1
        guard valueIndex < args.count else { throw GenerateCommandParseError.missingValue(flag: flag) }
        let value = args[valueIndex]
        switch flag {
        case "--plan": planPath = value
        case "--out": outputDirectory = value
        case "--ui-toolkit": uiToolkit = try parseUIToolkit(flag: flag, value: value)
        case "--context": contextPath = value
        case "--test-name": testName = value
        case "--var":
            let (name, assigned) = try parseAssignment(flag: flag, value: value)
            variables[name] = assigned
        default: throw GenerateCommandParseError.unexpectedArgument(flag)
        }
        index += 2
    }

    return ParsedGenerateArguments(
        planPath: planPath,
        outputDirectory: outputDirectory,
        allowIncomplete: allowIncomplete,
        uiToolkit: uiToolkit,
        contextPath: contextPath,
        testName: testName,
        variables: variables
    )
}

public func runGenerateTestCommand(
    options: GenerateTestOptions,
    emitters: StudioCodeEmitters
) throws -> CLIResult {
    try runGenerateTestCommand(options: options, emitters: emitters, extensionEmitter: ProcessFlowExtensionEmitter())
}

func runGenerateTestCommand(
    options: GenerateTestOptions,
    emitters: StudioCodeEmitters,
    extensionEmitter: any FlowExtensionEmitting
) throws -> CLIResult {
    let data = try Data(contentsOf: URL(fileURLWithPath: options.planPath))
    let decodedTest = try JSONDecoder().decode(StudioAuthoredTest.self, from: data)
    let pipeline = StudioTestGenerationPipeline(emitters: emitters)
    let prepared = try pipeline.prepare(
        decodedTest,
        contextPath: options.contextPath,
        discoveryDirectory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        testName: options.testName
    )
    let emitter: any StudioCodeEmitting
    var test: StudioAuthoredTest
    var refusedSteps: [RefusedExtensionStep] = []
    do {
        emitter = try pipeline.emitter(for: prepared, toolkit: options.uiToolkit)
        // A plan can record steps that never made it into toolOperations, or carry redacted values.
        // Generating anyway would produce a test that fails for reasons that point nowhere near the
        // real cause, so stop unless the caller explicitly accepts a partial test.
        try pipeline.checkCompleteness(prepared, allowIncomplete: options.allowIncomplete)
        // Flow extension steps are code only their extension can write.
        let toolkit = options.uiToolkit ?? prepared.requirements?.uiToolkit ?? .view
        test = try attachingExtensionCode(
            to: prepared,
            framework: extensionFramework(platform: prepared.platform, toolkit: toolkit),
            allowIncomplete: options.allowIncomplete,
            variables: options.variables,
            emitter: extensionEmitter,
            onRefused: { refusedSteps = $0 }
        )
    } catch let error as StudioGenerationError {
        if case .noEmitter = error {
            return CLIResult(output: error.description, exitCode: 64)
        }
        return CLIResult(output: error.description, exitCode: 65)
    } catch let error as ExtensionCodeError {
        return CLIResult(output: error.description, exitCode: 65)
    }

    if test.platform == .android, test.testContext?.kotlinPackage == nil,
       let package = options.outputDirectory.flatMap(kotlinPackage(forOutputDirectory:)) {
        test = test.replacingTestContext((test.testContext ?? StudioTestContext()).replacingKotlinPackage(package))
    }
    var exportedTest = test
    var generated = try emitter.generate(exportedTest)
    let launchWarning = generateWarnings(for: test, toolkitFlag: options.uiToolkit)

    guard let outputDirectory = options.outputDirectory else {
        // The source is the output, so the warning goes to standard error.
        if let launchWarning {
            FileHandle.standardError.write(Data("\(launchWarning)\n".utf8))
        }
        return CLIResult(output: generated.source, exitCode: 0)
    }

    let directoryURL = URL(fileURLWithPath: outputDirectory)
    try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    var fileURL = directoryURL.appendingPathComponent(generated.fileName)
    var collisionSuffix = 2
    while FileManager.default.fileExists(atPath: fileURL.path) {
        exportedTest = test.replacingName("\(test.name) \(collisionSuffix)")
        generated = try emitter.generate(exportedTest)
        fileURL = directoryURL.appendingPathComponent(generated.fileName)
        collisionSuffix += 1
    }
    try generated.source.write(to: fileURL, atomically: true, encoding: .utf8)
    try writeGenerationProvenance(
        plan: exportedTest, sourcePath: options.planPath, generatedFile: fileURL, refusedSteps: refusedSteps
    )
    return CLIResult(output: "Wrote \(fileURL.path)\(launchWarning.map { "\n\($0)" } ?? "")", exitCode: 0)
}

/// The warnings `generate test` prints for `test`, one per line, or `nil` when there are none.
func generateWarnings(for test: StudioAuthoredTest, toolkitFlag: UIToolkit? = nil) -> String? {
    let warnings = [
        composeContextWarning(for: test, toolkitFlag: toolkitFlag),
        unplacedLaunchWarning(for: test),
        KotlinStepFunctions.wholeUnderWrapperWarning(for: test),
        StableSelectorWarning.warning(for: test),
        WarmRelaunchWarning.warning(for: test),
        UntranslatableStepsWarning.warning(for: test),
        DroppedWaitWarning.warning(for: test),
        LibraryShadowWarning.warning(for: test),
        OptionalStepWarning.warning(for: test)
    ].compactMap(\.self)
    return warnings.isEmpty ? nil : warnings.joined(separator: "\n")
}

/// A warning naming the recorded launch environment keys the context leaves no place for, or `nil`.
func unplacedLaunchWarning(for test: StudioAuthoredTest) -> String? {
    let keys = LaunchPlacement.unplacedEnvironmentKeys(in: test)
    guard !keys.isEmpty else { return nil }
    let hint = test.platform == .android
        ? "give launchWrapper an {{extras}} placeholder, e.g. \"launchApp(extras = mapOf({{extras}}))\""
        : "set factoryOverride so the generated makeApplication() override configures the app"
    return "warning: the test context has no place for the flow's launch environment"
        + " (\(keys.joined(separator: ", "))), so the generated test does not set it; \(hint)."
}
