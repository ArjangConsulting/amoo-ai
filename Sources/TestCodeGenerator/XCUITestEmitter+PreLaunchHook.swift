import StudioProtocol

extension XCUITestEmitter {
    /// Where an XCUITest puts the steps a flow ran before its first launch.
    struct PreLaunchPlacement {
        /// The pre-launch lines and the test without them.
        var split: PreLaunchSteps.Split
        /// The context's `preLaunchHook` when its override holds them (a harness that launches the app,
        /// and steps before the launch), else `nil`: they go in `setUp`, right before `app.launch()`.
        var hook: StudioTestContext.PreLaunchHook?
    }

    /// The placement for `test`'s pre-launch steps. A `preLaunchHook` is parsed whenever the context
    /// sets it, so a malformed one is reported before the first flow that needs it.
    static func preLaunchPlacement(_ test: StudioAuthoredTest) throws -> PreLaunchPlacement {
        let context = test.testContext
        let declared = try context?.preLaunchHook.map { value -> StudioTestContext.PreLaunchHook in
            switch StudioTestContext.PreLaunchHook.parse(value) {
            case let .success(hook): hook
            case let .failure(problem):
                throw TestCodeGeneratorError.invalidContextValue(key: "preLaunchHook", reason: problem.reason)
            }
        }
        let harness = context?.harnessLaunchesApp == true
        let split = try PreLaunchSteps.emitterSplit(test, target: "XCUITest", hookDeclared: harness && declared != nil)
        let hook = harness && !split.lines.isEmpty ? declared : nil
        if let use = split.crossingUse {
            throw PreLaunchSteps.crossingRefusal(
                use, target: "XCUITest", scope: hook.map { "the \($0.name)() override" } ?? "setUp"
            )
        }
        if let hook, test.extensionCode?.requiresAsync == true, !hook.isAsync {
            let first = test.compiledPlan?.toolOperations?.first
            throw TestCodeGeneratorError.unsupportedOnTarget(
                tool: first.map(PreLaunchSteps.stepName(of:)) ?? StudioExtensionCode.operationTool,
                target: "the test context's preLaunchHook \"\(hook.signature)\"",
                reason: "the flow runs this step before the app's first launch, so it goes in the harness's"
                    + " pre-launch hook, and its extension's code needs async; declare the hook"
                    + " \"\(hook.name)() async throws\" (and the base class's method to match), or have the"
                    + " extension emit blocking calls"
            )
        }
        return PreLaunchPlacement(split: split, hook: hook)
    }
}

extension XCUITestEmitter.PreLaunchPlacement {
    /// The extension code the generated lifecycle holds. With the hook's override, the extensions'
    /// setup moves there, ahead of the steps, so `setUp` keeps none and the steps are not in it.
    func lifecycleCode(
        _ code: StudioExtensionCode,
        test: StudioAuthoredTest,
        asyncLifecycle: Bool
    ) throws -> StudioExtensionCode {
        guard hook != nil else {
            try XCUITestEmitter.checkPreLaunchLifecycle(test, code: code, asyncLifecycle: asyncLifecycle)
            return code
        }
        var lifecycle = code
        lifecycle.setUp = []
        return lifecycle
    }

    /// The hook's override, ending where the `setUp` override after it starts, or nothing without one.
    func hookOverride(setUpLines: [String]) -> String {
        hook.map {
            XCUITestEmitter.preLaunchHookSource($0, setUpLines: setUpLines, preLaunchLines: split.lines)
        } ?? ""
    }
}
