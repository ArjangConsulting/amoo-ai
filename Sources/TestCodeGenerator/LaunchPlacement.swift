import StudioProtocol

/// Where a generated test puts the flow's launch environment, shared by the emitters so each launch
/// site gets the same entries, and the keys a context leaves no place for are reported, not dropped
/// silently.
public enum LaunchPlacement {
    /// The placeholder in a Kotlin `launchWrapper` call template that receives the launch environment.
    static let extrasPlaceholder = "{{extras}}"

    /// The opening of a Kotlin `launchWrapper` call around the test body. A wrapper with `{{extras}}`
    /// receives the environment as `"KEY" to "value"` pairs, sorted by key; a plain function name is
    /// called as it is.
    static func kotlinWrapperOpening(
        _ wrapper: String,
        environment: [String: String],
        literal: (String) -> String
    ) -> String {
        guard wrapper.contains(extrasPlaceholder) else { return "        \(wrapper) {" }
        let pairs = environment.sorted { $0.key < $1.key }
            .map { "\(literal($0.key)) to \(literal($0.value))" }
            .joined(separator: ", ")
        return "        \(wrapper.replacingOccurrences(of: extrasPlaceholder, with: pairs)) {"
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
