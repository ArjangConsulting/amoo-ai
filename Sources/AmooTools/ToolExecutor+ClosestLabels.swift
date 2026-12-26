import AmooCore

extension DriverToolExecutor {
    /// `". Closest labels on screen: …"` for a label selector that matched nothing, else empty. It only
    /// informs: nothing is ever acted on in place of what the caller named.
    func closestLabelsHint(for selector: ElementSelector, driver: any PlatformDriver, appID: String?) async -> String {
        guard let wanted = selector.label ?? selector.containsText,
              let hierarchy = try? await driver.getViewHierarchy(appID: appID) else { return "" }
        let labels = Self.closestLabels(to: wanted, among: Self.labels(in: hierarchy))
        guard !labels.isEmpty else { return "" }
        return ". Closest labels on screen: " + labels.map { "'\($0)'" }.joined(separator: ", ")
    }

    private static func labels(in node: ViewNode) -> [String] {
        [node.label].compactMap(\.self) + node.children.flatMap(labels(in:))
    }

    /// Up to `limit` distinct labels sharing enough letter pairs with `wanted`, the most alike first.
    static func closestLabels(to wanted: String, among labels: [String], limit: Int = 3) -> [String] {
        func pairs(_ text: String) -> Set<String> {
            let characters = Array(text.lowercased())
            return Set(zip(characters, characters.dropFirst()).map { String([$0, $1]) })
        }
        let target = pairs(wanted)
        var seen: Set<String> = []
        return labels.filter { !$0.isEmpty && seen.insert($0).inserted }
            .map { label in
                let other = pairs(label)
                let total = target.count + other.count
                let shared = Double(2 * target.intersection(other).count)
                return (label: label, score: total == 0 ? 0 : shared / Double(total))
            }
            .filter { $0.score >= 0.4 }
            .sorted { ($0.score, $1.label) > ($1.score, $0.label) }
            .prefix(limit)
            .map(\.label)
    }
}
