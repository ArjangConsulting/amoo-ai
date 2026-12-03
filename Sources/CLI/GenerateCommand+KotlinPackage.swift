import Foundation

/// The Kotlin package a test written to `directory` belongs in, read from the path below a Gradle
/// source root: `app/src/androidTest/kotlin/com/example/app` gives `com.example.app`. A test with no
/// `package` line written there lands in the default package, where `am instrument -e class
/// com.example.app.<Name>` cannot find it. `nil` outside a `src/<set>/kotlin|java` root, at the root
/// itself, or when a folder is not a Kotlin identifier.
func kotlinPackage(forOutputDirectory directory: String) -> String? {
    let components = URL(fileURLWithPath: directory).standardizedFileURL.pathComponents
    guard let root = components.indices.last(where: { index in
        index >= 2 && ["kotlin", "java"].contains(components[index]) && components[index - 2] == "src"
    }) else { return nil }
    let segments = Array(components[(root + 1)...])
    guard !segments.isEmpty, segments.allSatisfy(isKotlinIdentifier) else { return nil }
    return segments.joined(separator: ".")
}

private func isKotlinIdentifier(_ segment: String) -> Bool {
    guard let first = segment.first, first.isLetter || first == "_" else { return false }
    return segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
}
