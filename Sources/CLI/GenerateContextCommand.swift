import AmooCore
import AmooLogging
import Foundation
import StudioProtocol
import TestCodeGenerator

/// `amoo generate context` — shows the test context `generate test` would use, per platform: where
/// it comes from (`--context`, the plan's embedded copy, or the `amoo.md` files found upward), which
/// file set each key, and which bindings are empty. An empty binding makes generation fall back to
/// raw-string selectors and private wait helpers without saying so; a plan's embedded context wins
/// over `amoo.md`, so a stale plan keeps generating with old values.
func renderGenerateContextHelp() -> String {
    """
    Usage: amoo generate context [--platform <ios|android|macos>] [--plan <plan.json>]
                                 [--context <amoo.md|test-context.json>] [--json] [--strict]

      Shows the test context `amoo generate test` would use, for each platform: its source,
      the amoo.md file that set each key, and the bindings that are unset or empty
      (selectorExpressions, waitBindings, assertionBindings, timeoutExpressions, helpers).

      --platform  One platform. Default: the plan's platform, else every platform with a context.
      --plan      Resolve as `generate test --plan` does: the plan's embedded context wins over
                  amoo.md. Reports the keys where it differs from the amoo.md files found now.
      --context   Resolve as `generate test --context` does: this file wins over everything.
      --json      Print JSON instead of text.
      --strict    Exit 1 when a binding is unset or empty, or the plan's context is out of date.
    """
}

struct GenerateContextOptions: Equatable {
    var platform: Platform?
    var planPath: String?
    var contextPath: String?
    var json = false
    var strict = false
}

func parseGenerateContextOptions(args: [String]) throws -> GenerateContextOptions {
    var options = GenerateContextOptions()
    var iterator = args.makeIterator()
    while let flag = iterator.next() {
        switch flag {
        case "--json": options.json = true
        case "--strict": options.strict = true
        case "--platform", "--plan", "--context":
            guard let value = iterator.next(), !value.hasPrefix("--") else {
                throw GeneratePlanParseError.missingValue(flag: flag)
            }
            if flag == "--platform" {
                guard let platform = Platform(rawValue: value.lowercased()) else {
                    throw GeneratePlanParseError.unexpectedArgument(value)
                }
                options.platform = platform
            } else if flag == "--plan" {
                options.planPath = value
            } else {
                options.contextPath = value
            }
        default:
            throw GeneratePlanParseError.unexpectedArgument(flag)
        }
    }
    return options
}

/// The resolved context of one platform, as the check reports it.
struct ResolvedContextReport {
    var platform: Platform
    /// `context`, `plan` or `amoo.md`; `none` when nothing supplies a context.
    var source: String
    var context: [String: Any]
    /// Context key -> the file that set it (the `--context` file, the plan, or an `amoo.md`).
    var origins: [String: String]
    var files: [String]
    var unsetBindings: [String]
    /// Keys where the plan's embedded context differs from the `amoo.md` files found now.
    var staleKeys: [String]
    /// Problems with entries generation would refuse, such as a malformed `selectorExpressions` pattern.
    var problems: [String] = []
    /// Suggestions that need no change to generate, such as a migration to a newer key.
    var notes: [String] = []

    var needsAttention: Bool {
        !unsetBindings.isEmpty || !staleKeys.isEmpty || !problems.isEmpty
    }

    var json: [String: Any] {
        [
            "platform": platform.rawValue, "source": source, "context": context, "origins": origins,
            "files": files, "unset_bindings": unsetBindings, "stale_plan_keys": staleKeys, "problems": problems,
            "notes": notes
        ]
    }
}

/// The bindings an app supplies so generated code uses its catalog and helpers.
let reportedContextBindings = [
    "selectorExpressions",
    "waitBindings",
    "assertionBindings",
    "timeoutExpressions",
    "helpers"
]

private let logger = AmooLogger.forType(subsystem: "amoo", ResolvedContextReport.self)

func runGenerateContextCommand(
    options: GenerateContextOptions,
    directory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
) throws -> CLIResult {
    logger.info("Resolving test context", context: "action=context plan=\(options.planPath != nil)")
    let plan = try options.planPath.map {
        try JSONDecoder().decode(
            StudioAuthoredTest.self,
            from: Data(contentsOf: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath))
        )
    }
    let platforms: [Platform] = if let platform = options.platform ?? plan?.platform {
        [platform]
    } else {
        try [.ios, .android, .macos].filter {
            try RepositoryTestProfile.discover(from: directory, platform: $0)?.targetPlatform == $0
        }
    }
    let reports = try platforms.map { try resolvedContext(for: $0, options: options, plan: plan, directory: directory) }
    let attention = options.strict && (reports.isEmpty || reports.contains(where: \.needsAttention))
    logger.info("Resolved test context", context: "action=context platforms=\(reports.count) attention=\(attention)")
    let output: String = if options.json {
        try String(
            bytes: JSONSerialization.data(
                withJSONObject: ["contexts": reports.map(\.json)], options: [.prettyPrinted, .sortedKeys]
            ),
            encoding: .utf8
        ) ?? ""
    } else {
        renderContextReports(reports)
    }
    return CLIResult(output: output, exitCode: attention ? 1 : 0)
}

func resolvedContext(
    for platform: Platform,
    options: GenerateContextOptions,
    plan: StudioAuthoredTest?,
    directory: URL
) throws -> ResolvedContextReport {
    let sources = try RepositoryTestProfile.discoveredSources(from: directory, platform: platform)
    let discovered = try RepositoryTestProfile.discover(from: directory, platform: platform)
    var origins: [String: String] = [:]
    for source in sources.reversed() {
        for key in source.keys {
            origins[key] = source.file.path
        }
    }
    let source: String
    let context: StudioTestContext?
    if let contextPath = options.contextPath {
        let path = (contextPath as NSString).expandingTildeInPath
        context = try RepositoryTestProfile.load(URL(fileURLWithPath: path), platform: platform)
        source = "context"
        origins = [:]
        for key in try contextObject(context).keys {
            origins[key] = path
        }
    } else if let embedded = plan?.testContext {
        context = embedded
        source = "plan"
        origins = try contextObject(embedded).keys.reduce(into: [:]) { $0[$1] = options.planPath ?? "plan" }
    } else {
        context = discovered
        source = context == nil ? "none" : "amoo.md"
    }
    let object = try contextObject(context)
    var stale: [String] = []
    if source == "plan" {
        let current = try contextObject(discovered)
        stale = Set(object.keys).union(current.keys).sorted().filter {
            canonicalJSON(object[$0]) != canonicalJSON(current[$0])
        }
    }
    let unset = reportedContextBindings.filter { isEmptyContextValue(object[$0]) }
    return ResolvedContextReport(
        platform: platform,
        source: source,
        context: object,
        origins: origins,
        files: sources.map(\.file.path),
        unsetBindings: unset,
        staleKeys: stale,
        problems: SelectorPatternCheck.problems(in: context?.selectorExpressions ?? [:])
            + (context?.systemDialogBindings?.problems ?? [])
            + (platform == .android ? [] : (context?.preLaunchHookProblems ?? []).map { "preLaunchHook: \($0)" }),
        notes: sharedHelperNotes(context)
    )
}

/// Whether a context value is absent, or an empty object or array.
func isEmptyContextValue(_ value: Any?) -> Bool {
    switch value {
    case let value as [String: Any]: value.isEmpty
    case let value as [Any]: value.isEmpty
    case nil, is NSNull: true
    default: false
    }
}

/// A key-sorted JSON rendering of one context value, `null` when absent. Compared as text because
/// `NSDictionary.isEqual` treats equal Swift `Bool` values as different on Linux.
private func canonicalJSON(_ value: Any?) -> Data? {
    try? JSONSerialization.data(withJSONObject: [value ?? NSNull()], options: [.sortedKeys])
}

/// The context as the JSON object its encoding writes, which omits defaults it does not set.
private func contextObject(_ context: StudioTestContext?) throws -> [String: Any] {
    guard let context else { return [:] }
    return try JSONSerialization.jsonObject(with: JSONEncoder().encode(context)) as? [String: Any] ?? [:]
}

func renderContextReports(_ reports: [ResolvedContextReport]) -> String {
    guard !reports.isEmpty else {
        return "No test context found: no amoo.md with an amoo-context block from here to the repository root."
    }
    return reports.map { report in
        var lines = ["\(report.platform.rawValue): \(report.source)"]
        if !report.files.isEmpty {
            lines.append("  amoo.md files, nearest first:")
            lines += report.files.map { "    \($0)" }
        }
        if !report.context.isEmpty {
            lines.append("  keys:")
            // The encoding writes some unset keys as empty values; only keys a source set are listed.
            let set = report.context.keys
                .filter { report.origins[$0] != nil || !isEmptyContextValue(report.context[$0]) }
            lines += set.sorted().map { key in
                "    \(key)\(report.origins[key].map { "  (\($0))" } ?? "")"
            }
        }
        if !report.unsetBindings.isEmpty {
            lines.append("  unset or empty: \(report.unsetBindings.joined(separator: ", "))")
        }
        if !report.staleKeys.isEmpty {
            lines.append("  plan differs from amoo.md on: \(report.staleKeys.joined(separator: ", "))")
        }
        lines += report.problems.map { "  problem: \($0)" }
        lines += report.notes.map { "  note: \($0)" }
        return lines.joined(separator: "\n")
    }.joined(separator: "\n\n")
}

/// The shared helper library opted into by its import line, which `useTestCommons` replaces.
private func sharedHelperNotes(_ context: StudioTestContext?) -> [String] {
    let markers = [
        "SwiftTestCommonsXCUI",
        "io.github.maniramezan.testcommons.compose.*",
        "io.github.maniramezan.testcommons.device.*"
    ]
    guard let context, let marker = context.imports.first(where: markers.contains) else { return [] }
    return [
        "imports lists \(marker) only to opt in to the shared helpers; \"useTestCommons\": true does the same "
            + "and the generated test imports each helper by name, so the line can be removed."
    ]
}
