import StudioProtocol

/// Where a generated test puts the flow's launch environment, shared by the emitters so each launch
/// site gets the same entries, and the keys a context leaves no place for are reported, not dropped
/// silently.
public enum LaunchPlacement {
    /// The placeholder in a Kotlin `launchWrapper` call template that receives the launch environment.
    static let extrasPlaceholder = "{{extras}}"

    /// The launch environment a generated test sets: the flow's recorded entries, then each flow
    /// extension's `launch_environment` key the flow does not set. An extension's value is code, so it
    /// is carried as a reference to an ``extensionScope(for:)`` entry, and every launch site renders it
    /// through the same `literal` as a recorded value.
    static func environment(for test: StudioAuthoredTest) -> [String: String] {
        let recorded = test.requirements?.launchEnvironment ?? [:]
        let fromExtensions = (test.extensionCode?.launchEnvironment ?? [:])
            .filter { recorded[$0.key] == nil }
            .reduce(into: [String: String]()) { $0[$1.key] = "${\(scopeName($1.key))}" }
        return recorded.merging(fromExtensions) { recorded, _ in recorded }
    }

    /// Scope entries for the extensions' launch environment code that ``environment(for:)`` refers to.
    static func extensionScope(for test: StudioAuthoredTest) -> [String: String] {
        (test.extensionCode?.launchEnvironment ?? [:]).reduce(into: [:]) { $0[scopeName($1.key)] = $1.value }
    }

    private static func scopeName(_ key: String) -> String {
        "\u{0}launch:\(key)"
    }

    /// Whether the context leaves no launch site that runs after the extensions' setup lines, where an
    /// extension's `launch_environment` code can go: an XCUITest harness that launches the app (it
    /// builds the app before the generated setup runs), or a Kotlin `launchWrapper` without `{{extras}}`.
    public static func hasNoSiteForExtensionKeys(in test: StudioAuthoredTest) -> Bool {
        guard let context = test.testContext else { return false }
        switch test.platform {
        case .ios, .macos:
            return context.harnessLaunchesApp
        case .android:
            return context.launchWrapper.map { !$0.contains(extrasPlaceholder) } ?? false
        }
    }

    /// The opening of a Kotlin `launchWrapper` call around the test body. A wrapper with `{{extras}}`
    /// receives the environment as `"KEY" to "value"` pairs, sorted by key; a plain function name is
    /// called as it is.
    static func kotlinWrapperOpening(
        _ wrapper: String,
        environment: [String: String],
        literal: (String) -> String
    ) -> String {
        guard wrapper.contains(extrasPlaceholder) else { return "        \(wrapper) {" }
        let pairs = kotlinPairs(environment, literal: literal)
        return "        \(wrapper.replacingOccurrences(of: extrasPlaceholder, with: pairs)) {"
    }

    /// `environment` as Kotlin `"KEY" to "value"` pairs, sorted by key, for an `{{extras}}` placeholder.
    static func kotlinPairs(_ environment: [String: String], literal: (String) -> String) -> String {
        environment.sorted { $0.key < $1.key }
            .map { "\(literal($0.key)) to \(literal($0.value))" }
            .joined(separator: ", ")
    }

    /// The recorded launch environment keys the generated test has nowhere to put, given the context:
    /// an XCUITest harness that launches the app with no `makeApplication()` override to configure,
    /// or a Kotlin `launchWrapper` named without `{{extras}}`. Generation still proceeds; the caller
    /// says which keys were left out.
    public static func unplacedEnvironmentKeys(in test: StudioAuthoredTest) -> [String] {
        let environment = test.requirements?.launchEnvironment ?? [:]
        guard !environment.isEmpty, let context = test.testContext else { return [] }
        switch test.platform {
        case .ios, .macos:
            guard context.harnessLaunchesApp, context.factoryOverride == nil else { return [] }
            if context.factoryOverrides.keys.contains(where: { environment[$0] != nil }) {
                return []
            }
            return environment.keys.sorted()
        case .android:
            guard let wrapper = context.launchWrapper, !wrapper.contains(extrasPlaceholder) else { return [] }
            return environment.keys.sorted()
        }
    }
}
