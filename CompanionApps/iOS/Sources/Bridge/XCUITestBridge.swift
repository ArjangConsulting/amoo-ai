#if os(macOS)
import AppKit
#endif
import ObjectiveC.runtime
import Synchronization
import XCTest

/// Single point of contact with Apple's XCUITest framework.
/// If Apple changes APIs, only this file changes.
///
/// All methods are `@MainActor` because XCUITest APIs must run on the main thread.
/// The gRPC server actor dispatches calls here; `@MainActor` ensures thread safety.
@MainActor
final class XCUITestBridge: @unchecked Sendable {
    // The always-running app of last resort. A Mac has no SpringBoard, and creating an
    // `XCUIApplication` for an app that is not installed raises there, so Finder stands in.
    #if os(macOS)
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.finder")
    #else
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    #endif

    /// Bundle ID of the companion's own host app, which must never be picked as a gesture target.
    ///
    /// XCUITest *activates* an application before delivering an interaction to it, so a gesture
    /// routed through `app` foregrounds the companion and lands in the fixture UI instead of the
    /// app under test. Excluding it from resolution is what keeps a tap on the real target.
    private let hostBundleID: String?

    /// The element most recently targeted by `tapElement`. Text RPCs arrive separately and XCTest
    /// otherwise resolves the first text field on screen, which can silently redirect input away
    /// from the field the caller just focused.
    private var lastTappedElementID: String?
    private var lastTappedElementLabel: String?

    /// The app under test, when the session named one. Deliberately lower priority than whatever
    /// is actually frontmost, so a system sheet — a permission alert, Sign in with Apple — still
    /// receives the gesture instead of having the bound app activated out from under it.
    private var targetBundleID: String?

    /// The most recent accessibility snapshot, reused for queries that arrive before anything can
    /// have changed it.
    ///
    /// `target.snapshot()` is the entire cost of a query RPC — measured on a booted iPhone 17 Pro,
    /// `find_elements` is 188ms and `describe_screen` 429ms, while a no-op RPC (`current_app`) is
    /// 3ms. So the gRPC hop is free and the tree walk is everything. Agents often query
    /// several times between actions ("did it appear?", "what's on screen?", then a selector
    /// lookup), and each of those was re-walking an identical tree.
    ///
    /// Correctness rests on two things:
    ///
    /// - **Every action invalidates.** `invalidateSnapshotCache()` is called by each gesture, text
    ///   entry and lifecycle RPC. If a new mutating RPC is added and forgets to call it, queries
    ///   after that action return pre-action state — so the call belongs next to the gesture, not
    ///   in a wrapper someone can route around.
    /// - **A short TTL bounds what invalidation cannot catch.** An app changes on its own: a
    ///   network response lands, an animation settles, a timer fires. No invalidation hook sees
    ///   any of that, so an entry expires on time as well as on action.
    ///
    /// The TTL is also what keeps polling assertions correct. `assert_visible`, `assert_enabled`
    /// and `assert_screen_changed` loop *host-side*, so the companion cannot tell a poll from a
    /// one-shot query and has nothing to bypass on. With expiry, a poll observes a change at worst
    /// one TTL late — a bounded delay inside a multi-second timeout. Without expiry the same loop
    /// would re-read identical bytes until its deadline and report a timeout for a change that did
    /// happen, which is why this cache must never be given an unbounded lifetime.
    private struct CachedSnapshot {
        let bundleID: String?
        let snapshot: XCUIElementSnapshot
        let takenAt: Date
    }

    private var cachedSnapshot: CachedSnapshot?

    /// XCTest waits for the target process to quiesce before and after every synthesized event.
    /// That is useful for standalone XCTest methods, but redundant here: the companion returns
    /// after injection and the host's assertion tools perform their own bounded polling. On an
    /// otherwise idle simulator those two implicit waits account for most of a ~430ms no-op tap.
    ///
    /// XCTest exposes no public switch, but its process flags are Objective-C runtime methods.
    /// Override the installed Xcode's pre/post-event flags, falling back to its older wait-method
    /// signatures. The lookup is guarded, so a future Xcode that removes or renames these methods
    /// simply retains the slower public behavior. Set `AMOO_IOS_WAIT_FOR_QUIESCENCE=1` to retain
    /// XCTest's waits while diagnosing an app that depends on them.
    private static let fastInteractionEnabled: Bool = {
        guard ProcessInfo.processInfo.environment["AMOO_IOS_WAIT_FOR_QUIESCENCE"] != "1",
              let processClass = NSClassFromString("XCUIApplicationProcess")
        else { return false }

        var replacedMethod = false

        // Only the PRE-event wait is skipped. Measured on a booted iPhone 17 Pro against
        // a sample app, alternating between two tabs and querying immediately with no settle time:
        //
        //                       no-op tap   tab-switching tap   stale reads
        //   quiescence kept       0.426s         0.439s              —
        //   pre + post skipped    0.291s         0.346s           6/20  (30%)
        //   pre only skipped      0.286s         0.390s           0/20
        //
        // Nearly all the saving is the pre-event wait, and it is free: skipping it costs nothing
        // in correctness because the companion resolves the element itself before injecting.
        // The post-event wait is the opposite — it costs ~44ms, but only on a tap that actually
        // changes the screen, which is exactly when something needs waiting for. Skipping it
        // makes a one-shot `describe_screen` or `find_elements` issued straight after a tap
        // return a mid-animation frame. Assertions poll and would converge, but a recorded
        // session captures that transitional state verbatim, and `SessionPlanCompiler`'s
        // pre-transition-inspection heuristic can then bake a transient element into a
        // generated test.
        let skipWait: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["shouldSkipPreEventQuiescence"] {
            let selector = NSSelectorFromString(name)
            if let method = class_getInstanceMethod(processClass, selector) {
                method_setImplementation(method, imp_implementationWithBlock(skipWait))
                replacedMethod = true
            }
        }

        if replacedMethod {
            skipPostEventWaitWhileTyping(processClass)
            return true
        }

        // Older XCTest versions have no skip flags, only the wait entrypoint itself. That one
        // carries `isPreEvent:`, so it can still be made to skip the pre-event wait alone —
        // chain to the original implementation for post-event rather than no-oping both.
        let currentSelector = NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")
        if let method = class_getInstanceMethod(processClass, currentSelector) {
            typealias WaitMethod = @convention(c) (AnyObject, Selector, Bool, Bool) -> Void
            let original = unsafeBitCast(method_getImplementation(method), to: WaitMethod.self)
            let skipPreEventOnly: @convention(block) (AnyObject, Bool, Bool)
                -> Void = { target, animations, isPreEvent in
                    guard isPreEvent else {
                        original(target, currentSelector, animations, isPreEvent)
                        return
                    }
                }
            method_setImplementation(method, imp_implementationWithBlock(skipPreEventOnly))
            replacedMethod = true
        }

        // The legacy signature has no `isPreEvent:` flag, so skipping it would take the post-event
        // wait with it. Leave it alone: the slower public behaviour beats a fast, racy one.

        return replacedMethod
    }()

    /// Set while `setText` types: XCTest then skips its wait for the app to go idle after the keys,
    /// and `setText` reads the field back itself for up to `typedTextSettleSeconds`.
    ///
    /// That wait has no timeout of its own short of about 30 s. On the first keyboard of an app's
    /// process, with AutoFill's QuickType bar up, the app can stay busy in XCTest's eyes after the text
    /// is fully in, so a fill that had worked hung until the test run's teardown killed the app.
    nonisolated private static let typingWithoutPostEventWait = Mutex(false)

    /// How long `setText` reads a field back for the text it typed before calling it not accepted.
    private static let typedTextSettleSeconds: TimeInterval = 2

    /// Makes XCTest's `shouldSkipPostEventQuiescence` true while `typingWithoutPostEventWait` is set,
    /// and leaves it as it was otherwise.
    nonisolated private static func skipPostEventWaitWhileTyping(_ processClass: AnyClass) {
        let selector = NSSelectorFromString("shouldSkipPostEventQuiescence")
        guard let method = class_getInstanceMethod(processClass, selector) else { return }
        typealias Flag = @convention(c) (AnyObject, Selector) -> Bool
        let original = unsafeBitCast(method_getImplementation(method), to: Flag.self)
        let skipWhileTyping: @convention(block) (AnyObject) -> Bool = { process in
            typingWithoutPostEventWait.withLock { $0 } || original(process, selector)
        }
        method_setImplementation(method, imp_implementationWithBlock(skipWhileTyping))
    }

    /// Deliberately short. It exists to collapse the burst of queries an agent issues about one
    /// screen state, not to hold a tree across anything a person would perceive as a wait.
    private static let snapshotCacheTTL: TimeInterval = 0.15

    init(app: XCUIApplication, targetBundleID: String? = nil, hostBundleID: String? = nil) {
        _ = Self.fastInteractionEnabled
        self.targetBundleID = targetBundleID.flatMap { $0.isEmpty ? nil : $0 }
        self.hostBundleID = hostBundleID ?? Self.bundleID(of: app)
    }

    /// A snapshot of `target`, reusing the cached one when it is for the same app and still within
    /// the TTL. Use for one-shot queries.
    private func snapshot(of target: XCUIApplication) -> XCUIElementSnapshot? {
        let bundleID = Self.bundleID(of: target)
        if let cached = cachedSnapshot,
           cached.bundleID == bundleID,
           Date().timeIntervalSince(cached.takenAt) < Self.snapshotCacheTTL {
            return cached.snapshot
        }
        return freshSnapshot(of: target)
    }

    /// A snapshot taken now, ignoring and replacing the cache.
    ///
    /// Every polling caller must use this. `assert_visible`, `assert_enabled` and
    /// `assert_screen_changed` loop until the screen changes; served a cached tree they would
    /// re-read the same bytes until the deadline and report a timeout for a change that did in
    /// fact happen. A stale read there converts a passing assertion into a guaranteed failure.
    private func freshSnapshot(of target: XCUIApplication) -> XCUIElementSnapshot? {
        guard let snapshot = try? target.snapshot() else { return nil }
        cachedSnapshot = CachedSnapshot(
            bundleID: Self.bundleID(of: target),
            snapshot: snapshot,
            takenAt: Date()
        )
        return snapshot
    }

    /// Drops the cached tree. Called by every RPC that can change what is on screen.
    private func invalidateSnapshotCache() {
        cachedSnapshot = nil
    }

    /// Rebinds the app under test mid-session. A real flow crosses app boundaries, so the target
    /// cannot be fixed for the lifetime of the companion.
    func setTargetApp(bundleID: String?) {
        defer { invalidateSnapshotCache() }
        targetBundleID = bundleID.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The bound app under test, if the session named one.
    func boundTargetBundleID() -> String? {
        targetBundleID
    }

    /// Bundle ID of whatever is frontmost, so a caller can tell where a gesture would land without
    /// paying for a screenshot to find out.
    func currentAppBundleID() -> String? {
        // Do not use `gestureTarget()` here: it deliberately returns the bound app even while
        // another app or system sheet is frontmost. Queries resolve the actual foreground process
        // first, which is the state this API promises to report.
        Self.bundleID(of: resolvedTargetApp(bundleID: nil, candidateBundleIDs: []))
    }

    /// `appID`'s own run state, via `XCUIApplication(bundleIdentifier:).state` directly —
    /// bypasses `resolvedTargetApp`/`currentAppBundleID`'s frontmost-guessing entirely, since the
    /// caller already knows exactly which bundle ID it cares about. A cheap property read: safe
    /// to poll, unlike `.snapshot()` on a backgrounded app (see GetAppStateResponse in
    /// actions.proto for why that distinction matters).
    func appState(appID: String) -> String {
        guard let app = Self.application(bundleID: appID) else { return "notRunning" }
        return switch app.state {
        case .runningForeground: "running"
        #if os(iOS)
        case .runningBackgroundSuspended: "suspended"
        #endif
        case .runningBackground: "suspended"
        case .notRunning: "notRunning"
        case .unknown: "unknown"
        @unknown default: "unknown"
        }
    }

    static let springboardBundleID = "com.apple.springboard"

    /// `XCUIApplication(bundleIdentifier:)`, or nil on macOS when no app with that ID is installed.
    ///
    /// On a Mac, XCTest raises an assertion for a bundle ID it cannot resolve, which ends the
    /// runner's one long-lived test and the server with it. iOS answers `.notRunning` instead.
    static func application(bundleID: String) -> XCUIApplication? {
        #if os(macOS)
        // Inside the runner's App Sandbox, Launch Services does not resolve an app outside the
        // standard locations, and XCTest asserts on such a bundle id even while the app is running.
        // A running app's own bundle URL always resolves, so it is preferred.
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.bundleURL
        guard let url = running ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        return XCUIApplication(url: url)
        #else
        return XCUIApplication(bundleIdentifier: bundleID)
        #endif
    }

    private static func bundleID(of application: XCUIApplication) -> String? {
        for name in ["bundleID", "bundleId", "bundleIdentifier"] {
            let selector = NSSelectorFromString(name)
            guard application.responds(to: selector),
                  let value = application.perform(selector)?.takeUnretainedValue() as? String,
                  value.contains(".")
            else { continue }
            return value
        }
        return nil
    }

    // MARK: - Touch

    func tap(x: Double, y: Double) async {
        defer { invalidateSnapshotCache() }
        clearLastTappedElement()
        await tapWithoutCacheInvalidation(x: x, y: y)
    }

    func doubleTap(x: Double, y: Double) async {
        defer { invalidateSnapshotCache() }
        #if os(macOS)
        gestureCoordinate(x: x, y: y).doubleClick()
        #else
        let point = CGPoint(x: x, y: y)
        if await touchOnSecondaryDisplay(from: point, to: nil, hold: 0, travel: 0, settle: 0.02) {
            _ = await touchOnSecondaryDisplay(from: point, to: nil, hold: 0, travel: 0, settle: 0.02)
            return
        }
        gestureCoordinate(x: x, y: y).doubleTap()
        #endif
    }

    func longPress(x: Double, y: Double, durationSeconds: TimeInterval) async {
        defer { invalidateSnapshotCache() }
        if await touchOnSecondaryDisplay(
            from: CGPoint(x: x, y: y), to: nil, hold: 0, travel: 0, settle: durationSeconds
        ) {
            return
        }
        if await fastTouch(from: CGPoint(x: x, y: y), to: nil, hold: 0, travel: 0, settle: durationSeconds) {
            return
        }
        gestureCoordinate(x: x, y: y).press(forDuration: durationSeconds)
    }

    /// A screen coordinate expressed against the app a gesture should land in.
    ///
    /// Coordinates were previously taken against `app` — the companion's own host app — so every
    /// tap activated the fixture and was delivered there, whatever was actually on screen.
    ///
    /// On macOS `x`/`y` are global points and the coordinate is anchored on a window, offset from
    /// that window's own origin: see ``macFrontWindow()`` for why the app itself cannot anchor it.
    func gestureCoordinate(x: Double, y: Double) -> XCUICoordinate {
        #if os(macOS)
        let anchor: XCUIElement = macFrontWindow() ?? gestureTarget()
        let origin = anchor.frame.standardized.origin
        if !origin.x.isFinite || !origin.y.isFinite {
            print("No window to anchor a gesture at (\(x), \(y)); it will not land")
        }
        return anchor.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x - origin.x, dy: y - origin.y))
        #else
        return gestureTarget().coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x, dy: y))
        #endif
    }

    /// Uses XCTest's runner-daemon event API when present. Unlike `XCUICoordinate.tap()`, this
    /// returns when synthesis completes without adding an implicit post-event confirmation wait.
    private func tapWithoutCacheInvalidation(x: Double, y: Double) async {
        #if os(macOS)
        gestureCoordinate(x: x, y: y).click()
        #else
        // App-root coordinate taps can report success without dismissing a SpringBoard alert.
        // Resolve the live alert button under the requested screen point and let XCTest target
        // that element directly; do not redirect taps elsewhere in an alert to an arbitrary button.
        let point = CGPoint(x: x, y: y)
        if springboard.alerts.firstMatch.exists,
           let button = springboard.alerts.buttons.allElementsBoundByIndex.first(where: { $0.frame.contains(point) }) {
            button.tap()
            return
        }
        // XCTest maps an interface point to the portrait screen space of the *main* display, so on
        // a multi-display device (iPhone Duo) whose app renders on a larger display the public
        // coordinate path lands at the wrong point and the event carries no display at all —
        // success is reported and the app never sees the touch. Address the host display and
        // do the orientation mapping against its own size instead.
        if let display = secondaryDisplay() {
            do {
                try await FastTapSynthesizer.tap(
                    at: display.portraitPoint(point),
                    orientation: .portrait,
                    displayID: display.id
                )
                return
            } catch {
                print("Display-addressed tap unavailable; falling back to XCUICoordinate.tap(): \(error)")
            }
        }
        guard FastTapSynthesizer.isAvailable else {
            gestureCoordinate(x: x, y: y).tap()
            return
        }
        do {
            // In the fixed portrait screen space XCTest synthesizes in, as `XCUICoordinate.tap()`
            // does. Handing it interface coordinates plus the interface orientation instead landed
            // every landscape tap a cell off — (509,315) selected the day at (581,387) — and missed
            // edge controls entirely, while reporting success.
            try await FastTapSynthesizer.tap(
                at: gestureCoordinate(x: x, y: y).screenPoint,
                orientation: .portrait
            )
        } catch {
            // Runtime lookup keeps future XCTest changes from breaking all taps. A synthesis error
            // happens before confirmation, so retrying through the public path is safe here.
            print("Fast tap unavailable; falling back to XCUICoordinate.tap(): \(error)")
            gestureCoordinate(x: x, y: y).tap()
        }
        #endif
    }

    /// Delivers a one-finger touch on the main display through XCTest's runner daemon, as taps are.
    ///
    /// `XCUICoordinate.press(forDuration:)` and `press(forDuration:thenDragTo:…)` wait for the app
    /// to go idle after the gesture, which is most of the 3–4s a swipe or long press took (a tap,
    /// already synthesized this way, took ~0.35s). Callers settle the screen themselves, so the
    /// gesture returns once it has been delivered. False means the caller should use the public API.
    private func fastTouch(
        from start: CGPoint,
        to end: CGPoint?,
        hold: TimeInterval,
        travel: TimeInterval,
        settle: TimeInterval
    ) async -> Bool {
        #if os(macOS)
        return false
        #else
        guard FastTapSynthesizer.isAvailable else { return false }
        do {
            // Portrait screen space, as for taps: see `tapWithoutCacheInvalidation(x:y:)`.
            try await FastTapSynthesizer.touch(
                from: gestureCoordinate(x: start.x, y: start.y).screenPoint,
                to: end.map { gestureCoordinate(x: $0.x, y: $0.y).screenPoint },
                hold: hold,
                travel: travel,
                settle: settle,
                orientation: .portrait,
                displayID: nil
            )
            return true
        } catch {
            // Synthesis fails before any event is delivered, so the public path is a safe retry.
            print("Fast touch unavailable; falling back to the public gesture API: \(error)")
            return false
        }
        #endif
    }

    /// The non-main display the target renders on, with the mapping from interface points to that
    /// display's portrait space; nil on single-display devices or when XCTest exposes no display id.
    private func secondaryDisplay() -> (id: UInt, portraitPoint: (CGPoint) -> CGPoint)? {
        #if os(macOS)
        return nil
        #else
        let screen = hostScreen()
        guard screen != XCUIScreen.main, let id = Self.displayID(of: screen) else { return nil }
        let size = gestureTarget().frame.standardized.size
        // The display's own rotation, not `XCUIDevice.orientation`: the device orientation can be
        // changed (and read back) without the large display ever turning.
        let rotation = screen.screenshot().image.imageOrientation
        return (id, { Self.portraitPoint(forInterfacePoint: $0, rotation: rotation, portraitSize: size) })
        #endif
    }

    /// Delivers a touch path to the secondary display; false means the caller should use the public API.
    private func touchOnSecondaryDisplay(
        from start: CGPoint,
        to end: CGPoint?,
        hold: TimeInterval,
        travel: TimeInterval,
        settle: TimeInterval
    ) async -> Bool {
        #if os(macOS)
        return false
        #else
        guard let display = secondaryDisplay() else { return false }
        do {
            try await FastTapSynthesizer.touch(
                from: display.portraitPoint(start),
                to: end.map(display.portraitPoint),
                hold: hold,
                travel: travel,
                settle: settle,
                orientation: .portrait,
                displayID: display.id
            )
            return true
        } catch {
            print("Display-addressed touch unavailable; falling back to the public gesture API: \(error)")
            return false
        }
        #endif
    }

    /// The target's frame in the space gestures are expressed in. On a secondary display the app
    /// reports its frame in portrait while the interface is laid out landscape, so the display's own
    /// bounds are used there; everywhere else it is the target's frame.
    private func interfaceFrame(of target: XCUIApplication) -> CGRect {
        guard secondaryDisplay() != nil else { return target.frame.standardized }
        return CGRect(origin: .zero, size: hostScreen().screenshot().image.size)
    }

    /// XCTest's private display identifier for `screen`, or nil when this XCTest doesn't expose one.
    static func displayID(of screen: XCUIScreen) -> UInt? {
        guard screen.responds(to: NSSelectorFromString("displayID")) else { return nil }
        return (screen.value(forKey: "displayID") as? NSNumber)?.uintValue
    }

    #if os(iOS)
    /// Maps a point in the interface's (rotated) space to the display's portrait framebuffer space,
    /// given how the framebuffer is rotated onto the display and its portrait size in points.
    private static func portraitPoint(
        forInterfacePoint point: CGPoint,
        rotation: UIImage.Orientation,
        portraitSize size: CGSize
    ) -> CGPoint {
        switch rotation {
        case .right, .rightMirrored: CGPoint(x: point.y, y: size.height - point.x)
        case .left, .leftMirrored: CGPoint(x: size.width - point.y, y: point.x)
        case .down, .downMirrored: CGPoint(x: size.width - point.x, y: size.height - point.y)
        default: point
        }
    }
    #endif

    /// The screen the gesture target renders on.
    ///
    /// A device with one screen always answers `XCUIScreen.main`. On a multi-display device
    /// (iPhone Duo) `main` is the outer display, which is black and unused while the app and its
    /// accessibility tree live on the large one, so screenshots and screen geometry read from
    /// `main` describe a screen the app is not on. The target's frame is in portrait space, so
    /// the match is on sorted dimensions, which also survives rotation.
    func hostScreen() -> XCUIScreen {
        #if os(macOS)
        return macHostScreen(for: macHostDisplay())
        #else
        let screens = XCUIScreen.screens
        guard screens.count > 1 else { return XCUIScreen.main }
        let frame = gestureTarget().frame.standardized
        guard !frame.isEmpty else { return XCUIScreen.main }
        let wanted = [frame.width, frame.height].sorted()
        if let cached = hostScreenCache, cached.wanted == wanted, screens.contains(cached.screen) {
            return cached.screen
        }
        let match = screens.first { screen in
            let size = screen.screenshot().image.size
            let dimensions = [size.width, size.height].sorted()
            return abs(dimensions[0] - wanted[0]) < 1.5 && abs(dimensions[1] - wanted[1]) < 1.5
        }
        let resolved = match ?? XCUIScreen.main
        hostScreenCache = (wanted, resolved)
        return resolved
        #endif
    }

    private var hostScreenCache: (wanted: [CGFloat], screen: XCUIScreen)?

    /// The app a gesture is delivered through.
    ///
    /// Deliberately ordered differently from ``resolvedTargetApp(bundleID:candidateBundleIDs:)``.
    /// Queries want whatever is frontmost, so system UI stays findable. Gestures want the app
    /// under test whenever it is foreground: SpringBoard reports itself as running-foreground too,
    /// and coordinate taps routed through it land on empty chrome and are silently swallowed —
    /// the command reports success and nothing happens. Falling through to the query order only
    /// once the target is no longer foreground is what keeps system sheets reachable.
    func gestureTarget() -> XCUIApplication {
        // The bound target wins whenever it is running at all, without asking for foreground. Two
        // reasons: an app launched outside this test process is not reliably reported as
        // `.runningForeground`, and SpringBoard *is* — so a foreground check hands gestures to
        // SpringBoard, whose window swallows coordinate taps and reports success while nothing
        // happens. Routing through the app is also correct when system UI is on top: the tap
        // synthesizes a touch at that screen point, which whatever is frontmost receives. Callers
        // that need to address a different process explicitly can pass a bundle ID or unbind with
        // `set_target_app`.
        if let bound = runningApp(targetBundleID) {
            return bound
        }
        return resolvedTargetApp(bundleID: nil, candidateBundleIDs: [])
    }

    // MARK: - Gestures

    func swipe(fromX: Double, fromY: Double, toX: Double, toY: Double, durationSeconds: TimeInterval) async {
        defer { invalidateSnapshotCache() }
        if await touchOnSecondaryDisplay(
            from: CGPoint(x: fromX, y: fromY),
            to: CGPoint(x: toX, y: toY),
            hold: 0.05,
            travel: durationSeconds,
            settle: 0
        ) {
            return
        }
        if await fastTouch(
            from: CGPoint(x: fromX, y: fromY),
            to: CGPoint(x: toX, y: toY),
            hold: 0.05,
            travel: durationSeconds,
            settle: 0
        ) {
            return
        }
        let start = gestureCoordinate(x: fromX, y: fromY)
        let end = gestureCoordinate(x: toX, y: toY)
        #if os(macOS)
        // A mouse drag between the two points; scrolling a Mac view goes through `scroll` instead.
        start.click(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
        #else
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0)
        #endif
    }

    /// A true drag: dwell at the origin long enough for the target to enter a drag
    /// state, travel to the destination at a velocity derived from `durationSeconds`,
    /// then settle briefly before releasing so drop targets register the finish.
    ///
    /// The origin dwell is what separates this from ``swipe(fromX:fromY:toX:toY:durationSeconds:)``,
    /// which uses a fixed 0.05s press purely to start the pan.
    func drag(
        fromX: Double,
        fromY: Double,
        toX: Double,
        toY: Double,
        durationSeconds: TimeInterval,
        holdSeconds: TimeInterval,
        settleSeconds: TimeInterval = XCUITestBridge.dropSettleSeconds
    ) async {
        defer { invalidateSnapshotCache() }
        if await touchOnSecondaryDisplay(
            from: CGPoint(x: fromX, y: fromY),
            to: CGPoint(x: toX, y: toY),
            hold: holdSeconds,
            travel: durationSeconds,
            settle: settleSeconds
        ) {
            return
        }
        if await fastTouch(
            from: CGPoint(x: fromX, y: fromY),
            to: CGPoint(x: toX, y: toY),
            hold: holdSeconds,
            travel: durationSeconds,
            settle: settleSeconds
        ) {
            return
        }
        let start = gestureCoordinate(x: fromX, y: fromY)
        let end = gestureCoordinate(x: toX, y: toY)

        let distance = hypot(toX - fromX, toY - fromY)
        let velocity: XCUIGestureVelocity = durationSeconds > 0
            ? XCUIGestureVelocity(rawValue: distance / durationSeconds)
            : .default

        #if os(macOS)
        start.click(
            forDuration: holdSeconds,
            thenDragTo: end,
            withVelocity: velocity,
            thenHoldForDuration: Self.dropSettleSeconds
        )
        #else
        start.press(
            forDuration: holdSeconds,
            thenDragTo: end,
            withVelocity: velocity,
            thenHoldForDuration: Self.dropSettleSeconds
        )
        #endif
    }

    /// Brief dwell at the destination before lifting, giving drop targets a chance to
    /// register the drag finishing over them.
    static let dropSettleSeconds: TimeInterval = 0.2

    /// Spreads (`scale` > 1, zoom in) or pinches (`scale` < 1, zoom out) two fingers around
    /// (`x`, `y`), inside `bounds` (the pinched element's frame) when given, else inside the target.
    /// Returns a failure message, or nil once the gesture was delivered.
    ///
    /// XCUITest's `pinch(withScale:velocity:)` can only pinch around an element's centre, so the
    /// two finger paths are synthesized directly; ``PinchGesture`` fits them inside the target.
    /// Without the synthesizer the public API is used, but only when the requested centre is the
    /// target's own centre — anywhere else it would pinch the wrong place and report success.
    func pinch(x: Double, y: Double, scale: Double, velocity: Double, bounds: CGRect?) async -> String? {
        #if os(macOS)
        return "pinch is not available on macOS: XCUITest has no two-finger gesture there"
        #else
        defer { invalidateSnapshotCache() }
        let target = gestureTarget()
        let frame = interfaceFrame(of: target)
        // Fingers outside the element land on its neighbours, so its pinch recognizer never fires.
        let fitted = bounds.map { $0.intersection(frame) }.flatMap { $0.isNull || $0.isEmpty ? nil : $0 } ?? frame
        let gesture: PinchGesture
        do {
            gesture = try PinchGesture(
                center: Point(x: x, y: y),
                scale: scale,
                velocity: velocity,
                bounds: Rect(x: fitted.minX, y: fitted.minY, width: fitted.width, height: fitted.height)
            )
        } catch {
            return "\(error)"
        }
        let display = secondaryDisplay()
        func screenPoint(_ point: Point) -> CGPoint {
            if let display {
                return display.portraitPoint(CGPoint(x: point.x, y: point.y))
            }
            return gestureCoordinate(x: point.x, y: point.y).screenPoint
        }
        let start = gesture.fingers(atRadius: gesture.startRadius)
        let end = gesture.fingers(atRadius: gesture.endRadius)
        do {
            try await FastTapSynthesizer.multiTouch(
                fingers: [
                    (screenPoint(start.0), screenPoint(end.0)),
                    (screenPoint(start.1), screenPoint(end.1))
                ],
                hold: Self.pinchLandSeconds,
                travel: gesture.durationSeconds,
                settle: Self.pinchSettleSeconds,
                orientation: .portrait,
                displayID: display?.id
            )
            return nil
        } catch {
            print("Two-finger synthesis unavailable for pinch: \(error)")
        }
        let isTargetCentre = abs(gesture.center.x - frame.midX) < 2 && abs(gesture.center.y - frame.midY) < 2
        guard display == nil, isTargetCentre else {
            return "pinch at (\(Int(x)), \(Int(y))) needs XCTest's event synthesizer, which this Xcode "
                + "does not expose; only a pinch at the screen centre can fall back to the public API"
        }
        // XCUITest requires the velocity's sign to match the direction: positive to zoom in.
        let magnitude = abs(gesture.effectiveScale - 1) / gesture.durationSeconds
        target.pinch(withScale: gesture.effectiveScale, velocity: scale > 1 ? magnitude : -magnitude)
        return nil
        #endif
    }

    /// Both fingers rest briefly before moving so the app registers two touches, not a pan.
    private static let pinchLandSeconds: TimeInterval = 0.05

    /// Fingers hold at the end before lifting, so the release doesn't add momentum to the zoom.
    private static let pinchSettleSeconds: TimeInterval = 0.1

    /// Scrolls the view so content in `direction` comes into view: `.down` reveals what is below, so
    /// the finger travels up.
    ///
    /// `distance` is points of finger travel, centred on the screen. It used to be handed to
    /// `swipeUp(velocity:)` as a *velocity*, so the default 300 became a slow 300 pt/s flick that
    /// barely moved a list and did nothing inside a sheet with the keyboard up.
    func scroll(direction: ScrollDirection, distance: Double) async {
        defer { invalidateSnapshotCache() }
        #if os(macOS)
        // A Mac app's own frame is infinite, so the app-wide swipe fallback cannot find a hit point
        // and fails the gesture; without a window there is nothing to scroll.
        guard let frame = macWindowFrame(for: "scroll") else { return }
        #else
        let frame = interfaceFrame(of: gestureTarget())
        guard !frame.isNull, !frame.isEmpty else {
            scrollWithDirectionalSwipe(direction: direction, distance: distance)
            return
        }
        #endif
        let (unitX, unitY): (Double, Double) = switch direction {
        case .down: (0, -1)
        case .up: (0, 1)
        case .right: (-1, 0)
        case .left: (1, 0)
        }
        let extent = unitX != 0 ? frame.width : frame.height
        let travel = min(max(distance, 1), extent * 0.7)
        let centre = (x: Double(frame.midX), y: Double(frame.midY))
        #if os(macOS)
        // The content moves the way the finger would have: `.down` moves it up.
        macScroll(at: CGPoint(x: centre.x, y: centre.y), by: CGVector(dx: unitX * travel, dy: unitY * travel))
        #else
        await drag(
            fromX: centre.x - unitX * travel / 2,
            fromY: centre.y - unitY * travel / 2,
            toX: centre.x + unitX * travel / 2,
            toY: centre.y + unitY * travel / 2,
            durationSeconds: 0.4,
            holdSeconds: 0.05,
            // The eased path already arrives at rest, so a scroll lifts after a short hold; the
            // 0.2-second dwell is for drop targets, and cost every scroll_to_element step a fifth
            // of a second per gesture.
            settleSeconds: 0.05
        )
        #endif
    }

    private func scrollWithDirectionalSwipe(direction: ScrollDirection, distance: Double) {
        let target = gestureTarget()
        switch direction {
        case .up:
            target.swipeDown(velocity: .init(distance))
        case .down:
            target.swipeUp(velocity: .init(distance))
        case .left:
            target.swipeRight(velocity: .init(distance))
        case .right:
            target.swipeLeft(velocity: .init(distance))
        }
    }

    /// Returns `false` when a selector was supplied but nothing matched, so the caller can report
    /// failure instead of silently swiping the whole target.
    ///
    /// Previously, when `id`/`label`/`containsText` matched no element — including the case where
    /// two rows in a list share the same accessibility label and the intended one isn't the first
    /// hit in tree-walk order — this fell through to a generic `target.swipeLeft()`/`swipeUp()`/
    /// etc. on the *whole* gesture target. XCUITest's directional swipe helpers start from wherever
    /// they choose within that target (typically its centre), which in a scrollable list can land on
    /// an entirely different row than the one named. The action still reported success, so a caller
    /// asking to swipe a specific labelled row could silently act on an unrelated one with no
    /// indication anything went wrong. Callers that want a screen-wide swipe should omit the
    /// selector entirely rather than pass one that might not resolve.
    ///
    /// With `travel`, the finger moves `travel.distance` points over `travel.milliseconds` from the
    /// element's centre, else the screen's, as the generated test's `swipe(from:by:milliseconds:)`
    /// does; without it, XCUITest's own directional swipe runs, as the generated `swipeUp()` does.
    @discardableResult
    func swipeInDirection(
        _ direction: ScrollDirection,
        id: String?,
        label: String?,
        containsText: String?,
        travel: SwipeTravel? = nil
    ) async -> Bool {
        defer { invalidateSnapshotCache() }
        let target = gestureTarget()
        let hasSelector = id != nil || label != nil || containsText != nil
        if hasSelector {
            // Swipes from the matched element's centre, using the same single-snapshot lookup as
            // `findElements` rather than enumerating live queries per element.
            for candidate in matchableElements(in: target, labeledOnly: true)
                where matches(candidate: candidate, id: id, label: label, containsText: containsText) {
                let frame = candidate.frame.standardized
                guard !frame.isNull, !frame.isEmpty else { continue }
                await swipeFromCentre(of: frame, direction: direction, travel: travel)
                return true
            }
            return false
        }
        #if os(macOS)
        if let frame = macWindowFrame(for: "swipe_in_direction") {
            await swipeFromCentre(of: frame, direction: direction, travel: travel)
        }
        return true
        #else
        if let travel {
            let frame = interfaceFrame(of: target)
            guard !frame.isNull, !frame.isEmpty else { return false }
            await swipeFromCentre(of: frame, direction: direction, travel: travel)
            return true
        }
        if secondaryDisplay() != nil {
            let frame = interfaceFrame(of: target)
            if !frame.isNull, !frame.isEmpty {
                await swipeFromCentre(of: frame, direction: direction)
                return true
            }
        }
        switch direction {
        case .up: target.swipeUp()
        case .down: target.swipeDown()
        case .left: target.swipeLeft()
        case .right: target.swipeRight()
        }
        return true
        #endif
    }

    // MARK: - Text

    func typeText(_ text: String) {
        defer { invalidateSnapshotCache() }
        guard let textInput = resolvedTextInput() else { return }
        focusForTextEntry(textInput)
        gestureTarget().typeText(text)
    }

    /// Presses one hardware key in the gesture target, which is where a person's keyboard would
    /// send it. Returns `false` for a key name this bridge does not know.
    func pressKey(_ name: String, modifiers: [String]) -> Bool {
        defer { invalidateSnapshotCache() }
        let named: [String: XCUIKeyboardKey] = [
            "left_arrow": .leftArrow, "right_arrow": .rightArrow, "up_arrow": .upArrow,
            "down_arrow": .downArrow, "return": .return, "escape": .escape, "tab": .tab,
            "space": .space, "delete": .delete, "home": .home, "end": .end,
            "page_up": .pageUp, "page_down": .pageDown
        ]
        let key: String
        if let special = named[name] {
            key = special.rawValue
        } else if name.count == 1 {
            key = name
        } else {
            return false
        }
        var flags: XCUIElement.KeyModifierFlags = []
        for modifier in modifiers {
            switch modifier {
            case "command": flags.insert(.command)
            case "shift": flags.insert(.shift)
            case "option": flags.insert(.option)
            case "control": flags.insert(.control)
            default: return false
            }
        }
        gestureTarget().typeKey(key, modifierFlags: flags)
        return true
    }

    func clearText(characterCount: Int?) {
        defer { invalidateSnapshotCache() }
        guard let textInput = resolvedTextInput() else { return }
        focusForTextEntry(textInput)

        let currentText = (textInput.value as? String) ?? ""
        let deleteCount = characterCount ?? currentText.count
        let deleteString = String(repeating: XCUIKeyboardKey.delete.rawValue, count: deleteCount)
        gestureTarget().typeText(deleteString)
    }

    /// What `setText` did, so a field that was found but did not take the text is not reported as
    /// "not found" — which sent callers retrying into a field that already held part of the value.
    enum SetTextOutcome {
        case set
        case fieldNotFound
        /// The field was focused and typed into, but did not read back the requested text.
        case valueNotAccepted
    }

    func setText(
        id: String?,
        label: String?,
        containsText: String?,
        text: String,
        bundleID: String?,
        candidateBundleIDs: [String]
    ) async -> SetTextOutcome {
        defer { invalidateSnapshotCache() }
        // The lookup's snapshot already holds the field's frame, text and placeholder. When the
        // selector names the text input itself, one tap focuses it with the caret where the deletes
        // need it: at the end of existing text. A tap at the centre, then a snapshot of the field,
        // then a second tap at its end took about half of a one-second set_text.
        let matches = findElements(
            id: id,
            label: label,
            containsText: containsText,
            bundleID: bundleID,
            candidateBundleIDs: candidateBundleIDs,
            labeledOnly: true
        )
        guard matches.count == 1, let target = matches.first else { return .fieldNotFound }
        let frame = target.frame.standardized
        guard !frame.isNull, !frame.isEmpty else { return .fieldNotFound }
        lastTappedElementID = target.id.isEmpty ? nil : target.id
        lastTappedElementLabel = target.label.isEmpty ? nil : target.label
        let isTextInput = target.type == "textField" || target.type == "secureTextField"
        let knownBefore = isTextInput ? (target.value == target.placeholder ? "" : target.value) : nil
        let tapAtEnd = !(knownBefore?.isEmpty ?? true)
        await tapWithoutCacheInvalidation(x: tapAtEnd ? frame.maxX - 8 : frame.midX, y: frame.midY)
        // `typeText`/`clearText` no-op when nothing resolves as a text input. Without this check
        // a tap that landed on a static label would still report the field as filled.
        guard let textInput = resolvedTextInput() else { return .fieldNotFound }
        let isSecure: Bool
        let before: String
        let fieldFrame: CGRect
        if let knownBefore {
            isSecure = target.isSecureTextEntry || target.type == "secureTextField"
            before = knownBefore
            fieldFrame = frame
        } else {
            // The selector named something that focuses a field rather than the field itself.
            guard let field = try? textInput.snapshot() else { return .fieldNotFound }
            isSecure = field.elementType == .secureTextField
            before = enteredText(value: field.value, placeholder: field.placeholderValue)
            fieldFrame = field.frame
            if !before.isEmpty {
                await placeCaretAtEnd(frame: fieldFrame, of: textInput)
            }
        }
        // Deletes and text go in one typeText call: each call has a fixed round trip of its own, which
        // made a one-character value into a prefilled field slower than eleven into an empty one.
        let keyboard = gestureTarget()
        let delete = XCUIKeyboardKey.delete.rawValue
        // A secure field reports a mask rather than what was typed, so an exact match is not
        // always available — but the content still has to have moved off what was there before.
        let accepted: (String) -> Bool = { after in
            after == text || (isSecure && !text.isEmpty && !after.isEmpty && after != before)
        }
        typeWithoutIdleWait(String(repeating: delete, count: before.count) + text, into: keyboard)
        var after = await readBack(textInput, until: accepted)
        if !isSecure, after != text {
            // The clear deletes as many characters as the field read back, from the caret. When the
            // caret sat left of the existing text, or the field reformats what it holds, that left
            // some of it behind and the new text landed beside it ("0" + "8" → "08"). One retry
            // that over-deletes (extra deletes on an empty field are harmless) settles it. The text
            // goes in only once the field reads empty: keys dropped under load once left the deletes
            // undone and the retry doubled the text ("user@exampuser@example.com").
            await placeCaretAtEnd(frame: fieldFrame, of: textInput)
            guard await emptied(textInput, deleting: max(after.count, before.count) + 4, with: keyboard) else {
                return .valueNotAccepted
            }
            typeWithoutIdleWait(text, into: keyboard)
            after = await readBack(textInput, until: accepted)
        }
        return accepted(after) ? .set : .valueNotAccepted
    }

    /// Types `keys` without XCTest's wait for the app to go idle afterwards; the caller reads the
    /// field back instead.
    private func typeWithoutIdleWait(_ keys: String, into keyboard: XCUIElement) {
        Self.typingWithoutPostEventWait.withLock { $0 = true }
        defer { Self.typingWithoutPostEventWait.withLock { $0 = false } }
        keyboard.typeText(keys)
    }

    /// The field's value once `done` holds, read every 100 ms for up to `typedTextSettleSeconds`, or
    /// the last value read.
    private func readBack(_ field: XCUIElement, until done: (String) -> Bool) async -> String {
        let deadline = Date().addingTimeInterval(Self.typedTextSettleSeconds)
        var value = currentText(of: field)
        while !done(value), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(100))
            value = currentText(of: field)
        }
        return value
    }

    /// Whether the field reads empty after `count` deletes, and, when keys were dropped, after
    /// selecting all of it and deleting once more.
    private func emptied(_ field: XCUIElement, deleting count: Int, with keyboard: XCUIElement) async -> Bool {
        let delete = XCUIKeyboardKey.delete.rawValue
        typeWithoutIdleWait(String(repeating: delete, count: count), into: keyboard)
        if await readsEmpty(field) {
            return true
        }
        keyboard.typeKey("a", modifierFlags: .command)
        typeWithoutIdleWait(delete, into: keyboard)
        return await readsEmpty(field)
    }

    /// Whether a read of `field` shows nothing typed, read as `readBack` does. A field that cannot be
    /// read does not count as empty.
    private func readsEmpty(_ field: XCUIElement) async -> Bool {
        func isEmpty() -> Bool {
            guard let snapshot = try? field.snapshot() else { return false }
            return enteredText(value: snapshot.value, placeholder: snapshot.placeholderValue).isEmpty
        }
        let deadline = Date().addingTimeInterval(Self.typedTextSettleSeconds)
        while !isEmpty() {
            guard Date() < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    /// Taps just inside the trailing edge of a field at `frame`, so deletes start from the end of its
    /// text. Through the synthesized tap `tap_element` uses: the public coordinate tap waited for the
    /// app to go idle first, which made a one-character `set_text` into a prefilled field take
    /// longer than an eleven-character one into an empty field.
    private func placeCaretAtEnd(frame: CGRect, of field: XCUIElement) async {
        let frame = frame.standardized
        guard !frame.isNull, !frame.isEmpty else {
            focusForTextEntry(field)
            return
        }
        await tapWithoutCacheInvalidation(x: frame.maxX - 8, y: frame.midY)
    }

    /// What the user has typed: XCUITest reports an empty field's placeholder as its value, which
    /// is not text to delete.
    private func enteredText(value: Any?, placeholder: String?) -> String {
        let value = (value as? String) ?? ""
        return value == placeholder ? "" : value
    }

    /// The field's value from one fresh snapshot.
    private func currentText(of field: XCUIElement) -> String {
        ((try? field.snapshot())?.value as? String) ?? ""
    }

    // MARK: - Navigation

    /// Taps the target app's back button, reporting whether there was one.
    ///
    /// UIKit identifies the navigation bar's back button as `BackButton` and labels it with the
    /// previous screen's title ("Fixture"), so a search for the label "Back" misses it. A button
    /// labelled "Back" stays the fallback for a back control an app draws itself. The lookup uses the
    /// gesture target, as every gesture does: a lookup with no app named resolves to the frontmost app,
    /// which skips this runner's own host app.
    func tapBackButton() async -> Bool {
        defer { invalidateSnapshotCache() }
        let target = gestureTarget()
        let candidates = [
            target.navigationBars.buttons.matching(identifier: "BackButton").firstMatch,
            target.buttons.matching(identifier: "BackButton").firstMatch,
            target.buttons.matching(NSPredicate(format: "label == %@", "Back")).firstMatch
        ]
        for button in candidates where button.exists {
            let frame = button.frame.standardized
            guard !frame.isNull, !frame.isEmpty else { continue }
            await tapWithoutCacheInvalidation(x: frame.midX, y: frame.midY)
            return true
        }
        return false
    }

    // MARK: - Accessibility Queries

    func findElements(
        id: String?,
        label: String?,
        containsText: String?,
        bundleID: String? = nil,
        candidateBundleIDs: [String] = [],
        labeledOnly: Bool = false
    ) -> [ElementSnapshot] {
        // A selector already excludes unlabeled elements — none of them can match an id, a label,
        // or a substring of one — so collecting them is pure work for a result that drops them.
        let namedOnly = labeledOnly || id != nil || label != nil || containsText != nil
        for app in searchOrder(bundleID: bundleID, candidateBundleIDs: candidateBundleIDs) {
            let found = matchableElements(in: app, labeledOnly: namedOnly)
                .filter { matches(candidate: $0, id: id, label: label, containsText: containsText) }
            if !found.isEmpty {
                return found
            }
        }
        return []
    }

    /// The processes a lookup should try, in order.
    ///
    /// An explicit bundle ID is taken at its word. Otherwise the resolved app is tried first and
    /// system UI second, because a permission alert or the Sign in with Apple sheet is drawn by a
    /// *different* process: it sits above the app on screen but is absent from the app's
    /// accessibility tree, so an app-scoped lookup correctly finds nothing for a control the user
    /// is looking straight at. Falling back only when the first pass finds nothing keeps the app's
    /// own matches preferred, and costs one extra snapshot exactly when the answer was going to be
    /// "not found" anyway.
    private func searchOrder(bundleID: String?, candidateBundleIDs: [String]) -> [XCUIApplication] {
        if let named = runningApp(bundleID) {
            return [named]
        }

        let resolved = resolvedTargetApp(bundleID: nil, candidateBundleIDs: candidateBundleIDs)
        #if os(macOS)
        return [resolved]
        #else
        guard Self.bundleID(of: resolved) != Self.springboardBundleID else { return [resolved] }
        return [resolved, springboard]
        #endif
    }

    func tapElement(
        id: String?,
        label: String?,
        containsText: String?,
        bundleID: String? = nil,
        candidateBundleIDs: [String] = []
    ) async -> Bool {
        defer { invalidateSnapshotCache() }
        // Shares `findElements`' search order, so a control in a system sheet is tappable by
        // label without the caller naming the process it happens to live in. The tap itself is by
        // coordinate, which is process-agnostic — only the lookup needed the scope.
        // Labeled only: a tap needs something the caller named, and an element with no identifier
        // or label is one only `tap` at a coordinate can reach.
        let matches = findElements(
            id: id,
            label: label,
            containsText: containsText,
            bundleID: bundleID,
            candidateBundleIDs: candidateBundleIDs,
            labeledOnly: true
        )
        guard matches.count == 1 else { return false }
        for candidate in matches {
            let frame = candidate.frame.standardized
            guard !frame.isNull, !frame.isEmpty else { continue }
            lastTappedElementID = candidate.id.isEmpty ? nil : candidate.id
            lastTappedElementLabel = candidate.label.isEmpty ? nil : candidate.label
            await tapWithoutCacheInvalidation(x: frame.midX, y: frame.midY)
            return true
        }

        return false
    }

    /// What XCUITest's own hit test said about one element.
    enum HitTestOutcome {
        case hittable
        case notHittable
        case unresolved
    }

    /// Whether a tap at the element's hit point reaches it, by XCUITest's `isHittable`.
    ///
    /// The host suspects occlusion from frame overlap and tree order, which cannot see paint order:
    /// a SwiftUI `.overlay` can come before the list it floats over in the accessibility tree.
    /// `isHittable` asks the accessibility hit test which element is actually on top at that point.
    /// It is a few round trips, so the host asks only when its own check found a block.
    ///
    /// `id` and `label` must both match exactly where given; `frame` picks one among duplicates.
    func hitTest(
        id: String,
        label: String,
        frame: CGRect?,
        bundleID: String? = nil,
        candidateBundleIDs: [String] = []
    ) -> HitTestOutcome {
        var predicates: [NSPredicate] = []
        if !id.isEmpty {
            predicates.append(NSPredicate(format: "identifier == %@", id))
        }
        if !label.isEmpty {
            predicates.append(NSPredicate(format: "label == %@", label))
        }
        guard !predicates.isEmpty else { return .unresolved }
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        for app in searchOrder(bundleID: bundleID, candidateBundleIDs: candidateBundleIDs) {
            let candidates = app.descendants(matching: .any).matching(predicate).allElementsBoundByIndex
            guard !candidates.isEmpty else { continue }
            guard let element = Self.closest(candidates.prefix(Self.maxHitTestCandidates), to: frame) else {
                return .unresolved
            }
            return element.isHittable ? .hittable : .notHittable
        }
        return .unresolved
    }

    /// How many same-named elements `hitTest` compares frames across before giving up.
    private static let maxHitTestCandidates = 8

    /// The candidate whose frame matches `frame` within a point; the only candidate when there is
    /// one and no frame to compare.
    private static func closest(_ candidates: ArraySlice<XCUIElement>, to frame: CGRect?) -> XCUIElement? {
        guard let frame else { return candidates.count == 1 ? candidates.first : nil }
        return candidates.first { candidate in
            let other = candidate.frame
            return abs(other.minX - frame.minX) < 1 && abs(other.minY - frame.minY) < 1
                && abs(other.width - frame.width) < 1 && abs(other.height - frame.height) < 1
        }
    }

    func getViewHierarchy(bundleID: String? = nil, candidateBundleIDs: [String] = []) -> ViewNodeSnapshot {
        let target = resolvedTargetApp(bundleID: bundleID, candidateBundleIDs: candidateBundleIDs)
        let viewport = visibleViewport(for: target)
        let maxDepth = 25
        // Use snapshot() to fetch the entire element tree in a single IPC call.
        // This is dramatically faster than querying individual XCUIElement properties,
        // where each .identifier, .label, .frame etc. is a separate round-trip.
        if let snapshot = snapshot(of: target) {
            return buildHierarchyFromSnapshot(snapshot, depth: 0, maxDepth: maxDepth, viewport: viewport, isRoot: true)
        }
        return buildHierarchy(element: target, depth: 0, maxDepth: maxDepth, viewport: viewport, isRoot: true)
    }

    func isKeyboardVisible() -> Bool {
        #if os(macOS)
        // A Mac never shows a software keyboard; text goes in through the hardware one.
        false
        #else
        // A keyboard element can outlive the keyboard on screen: after a dismissal, and while a field
        // keeps focus but its software keyboard is down. Only a keyboard whose frame reaches into the
        // app counts as up.
        let target = resolvedTargetApp(bundleID: nil, candidateBundleIDs: [])
        let keyboards = target.keyboards.allElementsBoundByIndex
        guard !keyboards.isEmpty else { return false }
        let viewport = visibleViewport(for: target)
        return keyboards.contains { keyboard in
            let onScreen = keyboard.frame.standardized.intersection(viewport)
            return !onScreen.isNull && onScreen.width >= 1 && onScreen.height >= 1
        }
        #endif
    }

    // MARK: - Screenshot

    func takeScreenshot() -> Data {
        #if os(macOS)
        return hostScreen().screenshot().pngRepresentation
        #else
        let screenshot = hostScreen().screenshot()
        let image = screenshot.image
        // In landscape the pixels stay in the portrait framebuffer and the rotation rides along
        // only as `imageOrientation`, which `pngRepresentation` drops. The PNG then came out
        // sideways while `screenInfo` — which reads the orientation-aware `image.size` — described
        // it as landscape, so every coordinate read off it mapped to the wrong point.
        guard image.imageOrientation != .up else { return screenshot.pngRepresentation }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in
            image.draw(at: .zero)
        }
        #endif
    }

    /// One capture, sized and encoded on the device, with the geometry read off the same frame.
    ///
    /// `fraction` is of native pixels per side; `pointResolution` asks for one pixel per point.
    /// Scaling here, before the image crosses gRPC, is what keeps a point-resolution capture a
    /// ninth of the pixels of a 3x screen; reading the geometry from this frame saves the second
    /// capture `screenInfo()` would take.
    func captureScreen(fraction requested: Double, pointResolution: Bool, jpegQuality: Double?) -> CapturedScreen {
        #if os(macOS)
        let info = screenInfo()
        return CapturedScreen(
            data: hostScreen().screenshot().pngRepresentation, format: "png", appliedScale: 0,
            points: info.points, pixels: info.pixels, density: info.scale
        )
        #else
        let screenshot = hostScreen().screenshot()
        let image = screenshot.image
        let density = Double(image.scale)
        let points = image.size
        let pixels = CGSize(width: points.width * density, height: points.height * density)
        let target = pointResolution ? 1 / max(density, 1) : (requested > 0 && requested < 1 ? requested : 1)
        let fraction = min(1, max(target, 0.05))
        let jpeg = jpegQuality != nil
        guard fraction < 1 || image.imageOrientation != .up || jpeg else {
            return CapturedScreen(
                data: screenshot.pngRepresentation, format: "png", appliedScale: 0,
                points: points, pixels: pixels, density: density
            )
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale * fraction
        format.opaque = true
        // Drawing also bakes in `imageOrientation`, which `pngRepresentation` drops in landscape.
        let renderer = UIGraphicsImageRenderer(size: points, format: format)
        let draw: (UIGraphicsImageRendererContext) -> Void = { _ in
            image.draw(in: CGRect(origin: .zero, size: points))
        }
        let data = if let jpegQuality {
            renderer.jpegData(withCompressionQuality: jpegQuality, actions: draw)
        } else {
            renderer.pngData(actions: draw)
        }
        return CapturedScreen(
            data: data, format: jpeg ? "jpeg" : "png", appliedScale: fraction < 1 ? fraction : 0,
            points: points, pixels: pixels, density: density
        )
        #endif
    }

    /// Both coordinate spaces in play, and the factor between them.
    ///
    /// Gestures take points; screenshots come back in pixels. On a 3x device those differ by a
    /// factor of three, so a coordinate read straight off a screenshot lands far off-screen —
    /// and silently, since a tap outside any control still reports success.
    func screenInfo() -> (points: CGSize, pixels: CGSize, scale: Double) {
        #if os(macOS)
        // A Mac screenshot's `NSImage.size` is in pixels, not points, so the points come from the
        // display's bounds and the scale from the ratio between the two.
        let display = macHostDisplay()
        let points = display.bounds.size
        let image = macHostScreen(for: display).screenshot().image
        let pixelWidth = image.representations.first.map { Double($0.pixelsWide) } ?? Double(points.width)
        let scale = points.width > 0 ? pixelWidth / Double(points.width) : 1
        #else
        let image = hostScreen().screenshot().image
        let points = image.size
        let scale = Double(image.scale)
        #endif
        let pixels = CGSize(width: points.width * scale, height: points.height * scale)
        return (points, pixels, scale)
    }

    /// Where the display the companion reports on starts, in the global space XCUITest frames and
    /// coordinates use. The handlers convert between that space and display-local points with it.
    /// Zero on iOS, where the screen is the whole space.
    func displayOrigin() -> CGPoint {
        #if os(macOS)
        macHostDisplay().bounds.origin
        #else
        .zero
        #endif
    }

    // MARK: - Private

    private func buildHierarchyFromSnapshot(
        _ snapshot: XCUIElementSnapshot,
        depth: Int,
        maxDepth: Int,
        viewport: CGRect,
        isRoot: Bool = false
    ) -> ViewNodeSnapshot {
        let children: [ViewNodeSnapshot] = if depth < maxDepth {
            snapshot.children.map {
                buildHierarchyFromSnapshot($0, depth: depth + 1, maxDepth: maxDepth, viewport: viewport)
            }.compactMap { child in
                child.isVisible || !child.children.isEmpty ? child : nil
            }
        } else {
            []
        }

        let visibleFrame = snapshotVisibleFrame(snapshot)
        let isVisible = isRoot || isSnapshotVisible(snapshot, visibleFrame: visibleFrame, viewport: viewport)
        let frame = Self.reportedFrame(snapshot.frame, isRoot: isRoot, viewport: viewport)

        return ViewNodeSnapshot(
            id: snapshot.identifier,
            label: snapshot.label,
            value: snapshot.value as? String ?? "",
            isSecureTextEntry: snapshot.elementType == .secureTextField,
            type: snapshot.elementType.amooTypeName,
            frame: frame,
            hitPoint: switchControlPoint(snapshot, viewport: viewport) ?? interactionPoint(
                frame: frame,
                visibleFrame: visibleFrame,
                viewport: viewport
            ),
            isEnabled: snapshot.isEnabled,
            isVisible: isVisible,
            children: children,
            placeholder: snapshot.placeholderValue,
            isSelected: snapshot.isSelected
        )
    }

    private func buildHierarchy(
        element: XCUIElement,
        depth: Int,
        maxDepth: Int,
        viewport: CGRect,
        isRoot: Bool = false
    ) -> ViewNodeSnapshot {
        let children: [ViewNodeSnapshot] = if depth < maxDepth {
            element.children(matching: .any).allElementsBoundByIndex.map {
                buildHierarchy(element: $0, depth: depth + 1, maxDepth: maxDepth, viewport: viewport)
            }.compactMap { child in
                child.isVisible || !child.children.isEmpty ? child : nil
            }
        } else {
            []
        }

        let isVisible = isRoot || isElementVisible(element, viewport: viewport)
        let frame = Self.reportedFrame(element.frame, isRoot: isRoot, viewport: viewport)

        return ViewNodeSnapshot(
            id: element.identifier,
            label: element.label,
            value: element.value as? String ?? "",
            isSecureTextEntry: element.elementType == .secureTextField,
            type: element.elementType.amooTypeName,
            frame: frame,
            hitPoint: interactionPoint(frame: frame, visibleFrame: nil, viewport: viewport),
            isEnabled: element.isEnabled,
            isVisible: isVisible,
            children: children,
            placeholder: element.placeholderValue,
            isSelected: element.isSelected
        )
    }

    /// The frame a hierarchy node reports. A Mac app's root element has an empty or infinite frame,
    /// so the root reports the display it is shown on instead; callers treat the root's frame as the
    /// visible screen, and an empty one made every tap point look off-screen.
    private static func reportedFrame(_ frame: CGRect, isRoot: Bool, viewport: CGRect) -> CGRect {
        #if os(macOS)
        isRoot ? viewport : frame
        #else
        frame
        #endif
    }

    private func visibleViewport(for target: XCUIApplication) -> CGRect {
        #if os(macOS)
        // A Mac app's frame is infinite; what is visible is what is on the display it reports on.
        return macHostDisplay().bounds
        #else
        let targetFrame = target.frame.standardized
        if !targetFrame.isNull, !targetFrame.isEmpty {
            return targetFrame
        }

        return CGRect(origin: .zero, size: hostScreen().screenshot().image.size).standardized
        #endif
    }

    private func isElementVisible(_ element: XCUIElement, viewport: CGRect) -> Bool {
        guard element.exists else {
            return false
        }

        let frame = element.frame.standardized
        guard !frame.isNull, !frame.isEmpty else {
            return false
        }

        return frame.intersects(viewport)
    }

    private func isSnapshotVisible(
        _ snapshot: XCUIElementSnapshot,
        visibleFrame: CGRect?,
        viewport: CGRect
    ) -> Bool {
        if let visibleFrame {
            let frame = visibleFrame.standardized
            return !frame.isNull && !frame.isEmpty && frame.intersects(viewport)
        }

        let frame = snapshot.frame.standardized
        return !frame.isNull && !frame.isEmpty && frame.intersects(viewport)
    }

    private func snapshotVisibleFrame(_ snapshot: XCUIElementSnapshot) -> CGRect? {
        guard let object = snapshot as? NSObject,
              let rawFrame = valueForSelector(named: "visibleFrame", on: object)
        else {
            return nil
        }

        if let value = rawFrame as? NSValue {
            #if os(macOS)
            return value.rectValue
            #else
            return value.cgRectValue
            #endif
        }

        return nil
    }

    /// Returns a point inside the on-screen portion of an element. A frame's geometric centre
    /// can be clipped outside a scroll view or covered by screen bounds, making it a poor fallback
    /// for elements that cannot be addressed by an accessibility selector.
    /// Where to tap a switch that spans a whole row, or `nil` for any other element.
    ///
    /// A SwiftUI `Toggle` in a `Form` or `List` reports one switch element as wide as its row, label
    /// included, so its centre lands on the label and the tap does not flip it. The control is the
    /// inner switch when XCUITest reports one; otherwise it sits at the edge opposite the label, which
    /// is the trailing edge in a left-to-right layout and the leading edge in a right-to-left one.
    private func switchControlPoint(_ snapshot: XCUIElementSnapshot, viewport: CGRect) -> CGPoint? {
        guard snapshot.elementType == .switch else { return nil }
        let frame = snapshot.frame.standardized
        guard frame.width > Self.switchRowMinimumWidth else { return nil }
        if let inner = Self.firstDescendant(of: snapshot, where: {
            $0.elementType == .switch && $0.frame.width < frame.width / 2
        }) {
            return interactionPoint(frame: inner.frame, visibleFrame: nil, viewport: viewport)
        }
        let label = Self.firstDescendant(of: snapshot) { $0.elementType == .staticText && !$0.frame.isEmpty }
        let labelLeads = label.map { $0.frame.midX <= frame.midX } ?? true
        let x = labelLeads ? frame.maxX - Self.switchControlInset : frame.minX + Self.switchControlInset
        return CGPoint(x: x, y: frame.midY)
    }

    private static func firstDescendant(
        of snapshot: XCUIElementSnapshot,
        depth: Int = 0,
        where matches: (XCUIElementSnapshot) -> Bool
    ) -> XCUIElementSnapshot? {
        guard depth < switchSearchDepth else { return nil }
        for child in snapshot.children {
            if matches(child) {
                return child
            }
            if let found = firstDescendant(of: child, depth: depth + 1, where: matches) {
                return found
            }
        }
        return nil
    }

    /// Wider than a bare `UISwitch` (51 pt) with room to spare: a switch this wide includes its row.
    private static let switchRowMinimumWidth: CGFloat = 100
    /// From a row's edge to the centre of its switch: the row's content margin plus half the control.
    private static let switchControlInset: CGFloat = 40
    private static let switchSearchDepth = 3

    private func interactionPoint(frame: CGRect, visibleFrame: CGRect?, viewport: CGRect) -> CGPoint {
        let preferred = (visibleFrame ?? frame).standardized.intersection(viewport.standardized)
        if !preferred.isNull, !preferred.isEmpty {
            return CGPoint(x: preferred.midX, y: preferred.midY)
        }
        return CGPoint(x: frame.midX, y: frame.midY)
    }

    /// Resolves the application a command applies to.
    ///
    /// Order matters. An explicit `bundleID` always wins. Otherwise the frontmost app wins, which
    /// is what makes system UI — permission alerts, Sign in with Apple — reachable without the
    /// caller naming a bundle ID it cannot know. The session's bound target is the fallback for
    /// when the app under test is merely backgrounded, and only then is it activated.
    ///
    /// The companion's own host app is excluded throughout: XCUITest activates an app before
    /// delivering an interaction, so resolving to it foregrounds the fixture and swallows the
    /// gesture. It is never launched either: the server runs in the UI-test runner process.
    func resolvedTargetApp(bundleID: String?, candidateBundleIDs: [String]) -> XCUIApplication {
        if let named = runningApp(bundleID) {
            return named
        }

        #if os(macOS)
        // On a Mac the frontmost app is usually whatever the user is working in, not a system
        // sheet over the app under test, so the bound target answers queries while it runs.
        if let bound = runningApp(targetBundleID) {
            return bound
        }
        #endif

        if let frontmost = frontmostActiveApplication() {
            return frontmost
        }

        if let bound = runningApp(targetBundleID) {
            return bound
        }

        if let frontmost = candidateBundleIDs
            .lazy
            .filter({ $0 != self.hostBundleID })
            .compactMap({ Self.application(bundleID: $0) })
            .first(where: { $0.state == .runningForeground }) {
            return frontmost
        }

        // SpringBoard is always running, so it is the one last resort that can be queried safely.
        return springboard
    }

    /// The app for `bundleID`, or `nil` when it is not running.
    ///
    /// Snapshotting a process that is not running makes XCTest record a failure, and a failure
    /// ends the runner's one long-lived test — taking the server down with it. That happens
    /// routinely: reinstalling the app under test terminates it while the companion stays bound
    /// to it. Callers fall through to whatever is actually on screen instead.
    private func runningApp(_ bundleID: String?) -> XCUIApplication? {
        guard let bundleID, !bundleID.isEmpty, let candidate = Self.application(bundleID: bundleID) else { return nil }
        switch candidate.state {
        case .notRunning, .unknown:
            return nil
        default:
            return candidate
        }
    }

    /// Prefer XCTest's active app list when available so we don't need a host-side
    /// scan across every installed bundle ID just to identify the frontmost app.
    ///
    /// The companion's own host app is filtered out: it is always running (it hosts this test
    /// bundle), so leaving it in would let it win the "frontmost" race and capture every gesture.
    private func frontmostActiveApplication() -> XCUIApplication? {
        #if os(macOS)
        // XCTest's private active-application list is empty on a Mac; AppKit knows the frontmost app.
        if let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier, bundleID != hostBundleID,
           let frontmost = Self.application(bundleID: bundleID), isSelectableTarget(frontmost) {
            return frontmost
        }
        #endif
        if let activeApps = invokeXCUIApplicationClassSelector(named: "activeApplications") as? [XCUIApplication],
           let frontmost = activeApps.first(where: { isSelectableTarget($0) }) {
            return frontmost
        }

        let selectors = ["activeAppsInfo", "activeApplications"]
        for selectorName in selectors {
            guard let rawValue = invokeXCUIApplicationClassSelector(named: selectorName) else { continue }
            for bundleID in extractBundleIDs(from: rawValue) where bundleID != hostBundleID {
                if let candidate = Self.application(bundleID: bundleID), candidate.state == .runningForeground {
                    return candidate
                }
            }
        }

        return nil
    }

    /// Foreground *and* not the companion itself.
    private func isSelectableTarget(_ candidate: XCUIApplication) -> Bool {
        guard candidate.state == .runningForeground else { return false }
        guard let hostBundleID else { return true }
        return Self.bundleID(of: candidate) != hostBundleID
    }

    private func invokeXCUIApplicationClassSelector(named name: String) -> Any? {
        let selector = NSSelectorFromString(name)
        guard let applicationClass = NSClassFromString("XCUIApplication"),
              let method = class_getClassMethod(applicationClass, selector)
        else {
            return nil
        }

        typealias Function = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
        let implementation = method_getImplementation(method)
        let function = unsafeBitCast(implementation, to: Function.self)
        return function(applicationClass, selector)?.takeUnretainedValue()
    }

    private func extractBundleIDs(from rawValue: Any) -> [String] {
        let values: [Any] = if let array = rawValue as? [Any] {
            array
        } else if let array = rawValue as? NSArray {
            array.compactMap(\.self)
        } else {
            [rawValue]
        }

        return values.compactMap { value in
            if let dict = value as? [String: Any] {
                return bundleID(from: Array(dict.values))
            }

            if let dict = value as? NSDictionary {
                return bundleID(from: dict.allValues)
            }

            if let object = value as? NSObject {
                return bundleID(from: [
                    valueForSelector(named: "bundleID", on: object) as Any,
                    valueForSelector(named: "bundleId", on: object) as Any,
                    valueForSelector(named: "bundleIdentifier", on: object) as Any
                ])
            }

            return nil
        }
    }

    private func bundleID(from values: [Any]) -> String? {
        for value in values {
            if let bundleID = value as? String, bundleID.contains(".") {
                return bundleID
            }
        }

        return nil
    }

    private func valueForSelector(named name: String, on object: NSObject) -> Any? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector) else {
            return nil
        }

        return object.perform(selector)?.takeUnretainedValue()
    }

    private func matches(
        candidate: ElementSnapshot,
        id: String?,
        label: String?,
        containsText: String?
    ) -> Bool {
        var isMatch = true

        if let id, !id.isEmpty {
            isMatch = isMatch && candidate.id == id
        }
        if let label, !label.isEmpty {
            isMatch = isMatch && candidate.label == label
        }
        if let containsText, !containsText.isEmpty {
            isMatch = isMatch && candidate.label.contains(containsText)
        }

        return isMatch
    }

    /// Every element a selector could match, read from one tree snapshot.
    ///
    /// This used to enumerate ten live `XCUIElementQuery`s and then read `.identifier`, `.label`,
    /// `.frame`, `.isEnabled` and `.isHittable` off each result — every one of those a separate
    /// IPC round trip. On a dense screen that is thousands of round trips, and it killed the
    /// companion outright: the launch log fills with `Find the Cell` until the stream closes.
    /// `snapshot()` fetches the whole tree in a single call and the walk happens in-process.
    ///
    /// Visibility is derived geometrically rather than from `isHittable`, which is itself a
    /// per-element round trip.
    private func matchableElements(in target: XCUIApplication, labeledOnly: Bool = false) -> [ElementSnapshot] {
        guard let root = snapshot(of: target) else { return [] }
        let viewport = visibleViewport(for: target)
        var named: [ElementSnapshot] = []
        var unlabeled: [ElementSnapshot] = []
        collectMatchable(root, depth: 0, viewport: viewport, into: &named, unlabeled: &unlabeled)
        // Some native wheel controls are omitted from the application's root snapshot.
        // Resolve only this control family through a bounded public query, not per-row queries.
        for wheel in target.pickerWheels.allElementsBoundByIndex.prefix(5) {
            guard let wheelSnapshot = try? wheel.snapshot() else { continue }
            let candidate = element(from: wheelSnapshot, viewport: viewport)
            if !named.contains(where: { $0.type == candidate.type && $0.frame == candidate.frame }) {
                named.append(candidate)
            }
        }
        guard !labeledOnly else { return named }
        // Named elements first, so the common case reads the same as it always did and the
        // frame-only entries are a tail the caller can ignore. Smallest first within the tail:
        // an icon button is a leaf a few dozen points across, while a full-bleed decorative
        // backdrop is the last thing anyone is looking for.
        return named + unlabeled.sorted { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
    }

    /// Walks the tree once, splitting what it finds into elements a selector could name and
    /// elements only a coordinate can reach.
    ///
    /// The two are collected separately, each against its own cap, so a screen dense with
    /// decorative nodes cannot spend the whole result budget before the walk reaches the labeled
    /// controls deeper in the tree.
    private func collectMatchable(
        _ snapshot: XCUIElementSnapshot,
        depth: Int,
        viewport: CGRect,
        into results: inout [ElementSnapshot],
        unlabeled: inout [ElementSnapshot]
    ) {
        guard depth <= Self.maxMatchDepth,
              results.count < Self.maxMatchResults || unlabeled.count < Self.maxUnlabeledResults
        else { return }

        // Anything carrying an identifier or a label, rather than a set of element types: SwiftUI
        // reports nearly every node in a snapshot tree as `.other`, so a type filter here matches
        // nothing at all. The live queries this replaced sidestepped that by resolving through
        // accessibility traits, which a snapshot walk cannot see.
        let isNamed = !snapshot.identifier.isEmpty || !snapshot.label.isEmpty
        if isNamed, results.count < Self.maxMatchResults {
            results.append(element(from: snapshot, viewport: viewport))
        } else if !isNamed,
                  unlabeled.count < Self.maxUnlabeledResults,
                  isReachableUnlabeledLeaf(snapshot, viewport: viewport) {
            // An icon-only control — a close button drawn as a bare SF Symbol, anything inside a
            // third-party paywall — has neither identifier nor label, so no selector reaches it
            // and it used to be absent from every query result. Reporting its frame is the whole
            // difference between "amoo cannot see this button" and one tap at a known point.
            unlabeled.append(element(from: snapshot, viewport: viewport))
        }

        for child in snapshot.children {
            collectMatchable(child, depth: depth + 1, viewport: viewport, into: &results, unlabeled: &unlabeled)
        }
    }

    /// Whether an unnamed node is worth reporting: a leaf, on screen, and big enough to tap.
    ///
    /// Containers are excluded because their frame is their children's bounding box — tapping one
    /// hits whatever happens to sit at its centre. Sub-`minTappableSpan` nodes are separators and
    /// hairlines, not controls.
    private func isReachableUnlabeledLeaf(_ snapshot: XCUIElementSnapshot, viewport: CGRect) -> Bool {
        guard snapshot.children.isEmpty else { return false }
        let frame = snapshot.frame.standardized
        guard !frame.isNull, !frame.isEmpty,
              frame.width >= Self.minTappableSpan, frame.height >= Self.minTappableSpan
        else { return false }
        return isSnapshotVisible(snapshot, visibleFrame: snapshotVisibleFrame(snapshot), viewport: viewport)
    }

    private func element(from snapshot: XCUIElementSnapshot, viewport: CGRect) -> ElementSnapshot {
        let visibleFrame = snapshotVisibleFrame(snapshot)
        return ElementSnapshot(
            isSelected: snapshot.isSelected,
            id: snapshot.identifier,
            label: snapshot.label,
            value: (snapshot.value as? String) ?? "",
            type: snapshot.elementType.amooTypeName,
            frame: snapshot.frame,
            hitPoint: switchControlPoint(snapshot, viewport: viewport)
                ?? interactionPoint(frame: snapshot.frame, visibleFrame: visibleFrame, viewport: viewport),
            isEnabled: snapshot.isEnabled,
            isSecureTextEntry: snapshot.elementType == .secureTextField,
            isVisible: isSnapshotVisible(
                snapshot,
                visibleFrame: visibleFrame,
                viewport: viewport
            ),
            placeholder: snapshot.placeholderValue,
            toolkitType: snapshot.elementType.toolkitName
        )
    }

    /// A directional swipe centred on `frame`, travelling a quarter of its span.
    private func swipeFromCentre(of frame: CGRect, direction: ScrollDirection, travel: SwipeTravel? = nil) async {
        let dx = travel?.distance ?? frame.width / 4
        let dy = travel?.distance ?? frame.height / 4
        let seconds = travel.map { TimeInterval($0.milliseconds) / 1000 }
        let (toX, toY): (CGFloat, CGFloat) = switch direction {
        case .up: (frame.midX, frame.midY - dy)
        case .down: (frame.midX, frame.midY + dy)
        case .left: (frame.midX - dx, frame.midY)
        case .right: (frame.midX + dx, frame.midY)
        }
        #if os(macOS)
        // A trackpad swipe on a Mac is a scroll; the content follows the direction of the swipe.
        macScroll(at: CGPoint(x: frame.midX, y: frame.midY), by: CGVector(dx: toX - frame.midX, dy: toY - frame.midY))
        #else
        if await touchOnSecondaryDisplay(
            from: CGPoint(x: frame.midX, y: frame.midY),
            to: CGPoint(x: toX, y: toY),
            hold: 0.05,
            travel: seconds ?? 0.3,
            settle: 0
        ) {
            return
        }
        gestureCoordinate(x: frame.midX, y: frame.midY).press(
            forDuration: 0.05,
            thenDragTo: gestureCoordinate(x: toX, y: toY),
            withVelocity: travel.map { XCUIGestureVelocity($0.distance / CGFloat(seconds ?? 1)) } ?? .default,
            thenHoldForDuration: 0
        )
        #endif
    }

    /// Bounds on a pathological tree, so a dense screen degrades into a truncated answer instead
    /// of taking the companion down with it.
    private static let maxMatchDepth = 40
    private static let maxMatchResults = 500

    /// Unlabeled leaves get a smaller budget of their own: they are a fallback for controls no
    /// selector can name, not a reason for a result set to double in size.
    private static let maxUnlabeledResults = 100

    /// Points below which an unnamed leaf is treated as decoration rather than a control. Apple's
    /// minimum touch target is 44pt; this is deliberately looser, since a small icon button often
    /// draws smaller than its hit area.
    private static let minTappableSpan: CGFloat = 12

    private func resolvedTextInput() -> XCUIElement? {
        let target = gestureTarget()
        // The field just tapped, looked up by its identifier: one query per input type, instead of
        // enumerating every text input and reading each one's identifier over IPC.
        if let id = lastTappedElementID {
            for inputs in [target.textFields, target.textViews, target.secureTextFields] {
                let field = inputs.matching(identifier: id).firstMatch
                if field.exists {
                    return field
                }
            }
        }
        let candidates = textInputCandidates(in: target)

        if let id = lastTappedElementID,
           let selected = candidates.first(where: { $0.identifier == id && $0.exists }) {
            return selected
        }

        if let label = lastTappedElementLabel,
           let selected = candidates.first(where: { $0.label == label && $0.exists }) {
            return selected
        }

        // After a tap at a screen point there is no tapped element to look up: the text goes where the
        // keyboard is, not into the first field on screen (which the tap below would focus instead).
        if let focused = candidates.first(where: { $0.exists && Self.hasKeyboardFocus($0) }) {
            return focused
        }

        for candidate in candidates where candidate.exists && candidate.isHittable {
            return candidate
        }

        for candidate in candidates where candidate.exists {
            return candidate
        }

        return nil
    }

    /// Whether `element` holds the keyboard focus. XCUITest exposes it only through key-value coding, so
    /// an element that does not answer the key counts as unfocused rather than raising.
    private static func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        guard element.responds(to: NSSelectorFromString("hasKeyboardFocus")) else { return false }
        return element.value(forKey: "hasKeyboardFocus") as? Bool ?? false
    }

    private func clearLastTappedElement() {
        lastTappedElementID = nil
        lastTappedElementLabel = nil
    }

    private func textInputCandidates(in target: XCUIApplication) -> [XCUIElement] {
        target.descendants(matching: .textField).allElementsBoundByIndex +
            target.descendants(matching: .textView).allElementsBoundByIndex +
            target.descendants(matching: .secureTextField).allElementsBoundByIndex
    }

    private func focus(_ element: XCUIElement) {
        if element.isHittable {
            element.tap()
            return
        }

        let frame = element.frame.standardized
        guard !frame.isNull, !frame.isEmpty else { return }

        let target = resolvedTargetApp(bundleID: nil, candidateBundleIDs: [])
        let coordinate = target.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        coordinate.tap()
    }

    private func focusForTextEntry(_ element: XCUIElement) {
        guard element.exists else { return }

        if element.isHittable {
            let coordinate = element.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5))
            coordinate.tap()
            return
        }

        let frame = element.frame.standardized
        guard !frame.isNull, !frame.isEmpty else {
            focus(element)
            return
        }

        // Through the gesture target, like every other coordinate: this went through the host app,
        // which XCUITest activates first — foregrounding the fixture instead of focusing the field.
        let coordinate = gestureTarget().coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.maxX - 8, dy: frame.midY))
        coordinate.tap()
    }
}

// MARK: - Element type names

extension XCUIElement.ElementType {
    /// A stable name the host maps onto its `ElementType`.
    ///
    /// Interpolating the enum directly yields `XCUIElementType(rawValue: 9)`: imported Objective-C
    /// enums carry no Swift case names. That left every element classified as `other`, so the host
    /// found no interactable elements on any screen.
    var amooTypeName: String {
        switch self {
        case .button, .radioButton, .checkBox, .popUpButton, .menuButton, .toolbarButton, .key, .link,
             .menuItem, .tab:
            "button"
        case .textField, .searchField, .textView:
            "textField"
        case .secureTextField:
            "secureTextField"
        case .staticText:
            "staticText"
        case .image, .icon:
            "image"
        case .cell:
            "cell"
        case .scrollView:
            "scrollView"
        case .table:
            "table"
        case .collectionView:
            "collectionView"
        case .navigationBar:
            "navigationBar"
        case .tabBar:
            "tabBar"
        case .switch, .toggle:
            "switch"
        case .slider:
            "slider"
        case .segmentedControl, .picker, .pickerWheel, .datePicker:
            "picker"
        case .alert:
            "alert"
        case .sheet:
            "sheet"
        case .webView:
            "webView"
        default:
            "other"
        }
    }
}

/// A screenshot and the screen geometry of the same frame.
struct CapturedScreen: Sendable {
    let data: Data
    /// `png` or `jpeg`.
    let format: String
    /// Fraction of native pixels per side applied; 0 when the image is native.
    let appliedScale: Double
    let points: CGSize
    let pixels: CGSize
    /// Native pixels per point.
    let density: Double
}
