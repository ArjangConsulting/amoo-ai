/// English prompts and non-affirmative actions shared by live interactions and generated tests.
package enum ApplePromptPolicy {
    package static let springboard = "com.apple.springboard"
    package static let safari = "com.apple.SafariViewService"
    package static let passwordTitles = [
        "Save Password", "Save this password", "Would you like to save this password",
        "Update Password", "Update saved password"
    ]
    package static let accountTitles = [
        "Sign in to Apple Account", "Apple Account Verification", "Apple Account Required", "Apple ID Verification"
    ]
    package static let actions = ["Not Now", "Cancel", "No Thanks", "Don't Save"]
}
