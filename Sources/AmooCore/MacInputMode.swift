/// How amoo delivers input to an app on this Mac.
public enum MacInputMode: String, Sendable, Equatable, CaseIterable {
    /// Through the XCUITest companion: real clicks and keystrokes, which move the cursor and bring
    /// the app in front of whatever the user is doing.
    case foreground
    /// From the host, through the Accessibility API, keystrokes posted to the app's process and
    /// ScreenCaptureKit, so the cursor and the frontmost app stay the user's. A step that cannot run
    /// this way runs in the foreground instead, with a warning naming why.
    case background
}
