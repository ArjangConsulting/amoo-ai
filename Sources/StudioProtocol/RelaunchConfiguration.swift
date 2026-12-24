/// The launch configuration a `relaunch_application` starts the app with when it is not the
/// session's own, such as a second launch that switches a feature flag or the app's language.
///
/// A relaunch with the session's configuration carries none, and at most `without_environment`.
/// One with a configuration carries all of it, in two arguments: `launch_args`, one argument per
/// line, and `environment`, one `KEY=value` per line. Both are always present, so an empty value
/// means none.
public struct RelaunchConfiguration: Equatable, Sendable {
    /// The argument holding the launch arguments, one per line.
    public static let argumentsKey = "launch_args"
    /// The argument holding the launch environment, one `KEY=value` per line.
    public static let environmentKey = "environment"

    /// The argument, `true` when present, saying the author accepts that this relaunch keeps the app's
    /// process in an Android test. It is not part of the configuration and never changes the code.
    public static let warmRelaunchOKKey = "warm_relaunch_ok"

    public var arguments: [String]
    public var environment: [String: String]

    public init(arguments: [String], environment: [String: String]) {
        self.arguments = arguments
        self.environment = environment
    }

    /// The configuration `operation` relaunches with, or `nil` when it relaunches with the
    /// session's own.
    public init?(of operation: StudioToolOperation) {
        let rawArguments = operation.arguments[Self.argumentsKey]
        let rawEnvironment = operation.arguments[Self.environmentKey]
        guard rawArguments != nil || rawEnvironment != nil else { return nil }
        arguments = Self.lines(rawArguments)
        environment = Self.lines(rawEnvironment).reduce(into: [:]) { result, line in
            guard let equals = line.firstIndex(of: "="), equals != line.startIndex else { return }
            result[String(line[..<equals])] = String(line[line.index(after: equals)...])
        }
    }

    /// The `relaunch_application` arguments that carry this configuration.
    public var operationArguments: [String: String] {
        [
            Self.argumentsKey: arguments.joined(separator: "\n"),
            Self.environmentKey: environment.sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: "\n")
        ]
    }

    private static func lines(_ raw: String?) -> [String] {
        (raw ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }
}
