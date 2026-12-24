import Foundation

/// English prompts and non-affirmative actions shared by live interactions and generated tests.
package enum ApplePromptPolicy {
    /// SpringBoard draws the alerts iOS services post over any app, such as "Apple Account Verification",
    /// and the app's tree never shows them. It always runs in the foreground, so its state says nothing
    /// about an alert on its way.
    package static let springboard = "com.apple.springboard"
    /// Safari's view service draws "Save Password?" and "Update Password?" over the app in a remote view
    /// that is not part of SpringBoard's tree. When the link that shows the sheet inside the app's tree
    /// drops, only a read of this process finds it.
    package static let safari = "com.apple.SafariViewService"
    package static let passwordTitles = [
        "Save Password", "Save this password", "Would you like to save this password",
        "Update Password", "Update saved password"
    ]
    package static let accountTitles = [
        "Sign in to Apple Account", "Apple Account Verification", "Apple Account Required", "Apple ID Verification"
    ]
    package static let actions = ["Not Now", "Cancel", "No Thanks", "Don't Save"]

    /// The prompts that can show in the tree of `host`, or in the app's own tree when it is nil. The app's
    /// tree links only to sheets Safari's view service draws, so an account title there is the app's own.
    package static func titles(for host: String?) -> [String] {
        host == springboard ? accountTitles : passwordTitles
    }

    /// Whether `title` starts with one of `titles`, ignoring case and surrounding spaces.
    package static func matches(_ title: String, _ titles: [String]) -> Bool {
        let title = title.trimmingCharacters(in: .whitespaces).lowercased()
        return titles.contains { title.hasPrefix($0.lowercased()) }
    }
}
