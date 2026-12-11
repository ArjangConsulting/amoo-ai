import Foundation

public extension StudioTestContext {
    /// How generated code is laid out, for a host test target that lints it strictly. Absent, a
    /// generated XCUITest keeps its default layout; generated Kotlin always follows ktlint's
    /// `ktlint_official` style and wraps at 120 characters unless `maxLineLength` says otherwise.
    struct CodeStyle: Codable, Equatable, Sendable {
        /// The longest line generated code may have. A longer statement is wrapped: inside its trailing
        /// closure, before each `.` of a call chain, then one argument per line with the closing
        /// parenthesis on its own line (Kotlin also moves a multi-line value after its `=`).
        public var maxLineLength: Int?
        /// Swift: every element local the test body declares states its type (`let row: XCUIElement`),
        /// for SwiftLint's `explicit_type_interface`. The `app` property keeps the context's
        /// `appFactory` as written: the default `XCUIApplication()` needs no annotation where the rule
        /// allows redundancy, and a factory's own type is the repository's to state.
        public var explicitTypes: Bool

        public init(maxLineLength: Int? = nil, explicitTypes: Bool = false) {
            self.maxLineLength = maxLineLength
            self.explicitTypes = explicitTypes
        }

        public init(from decoder: Decoder) throws {
            let container = try StrictKeys.container(decoder, CodeStyleKey.self, named: "codeStyle")
            maxLineLength = try container.decodeIfPresent(Int.self, forKey: .maxLineLength)
            explicitTypes = try container.decodeIfPresent(Bool.self, forKey: .explicitTypes) ?? false
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodeStyleKey.self)
            try container.encodeIfPresent(maxLineLength, forKey: .maxLineLength)
            if explicitTypes {
                try container.encode(explicitTypes, forKey: .explicitTypes)
            }
        }
    }
}

private enum CodeStyleKey: String, CodingKey, CaseIterable {
    case maxLineLength, explicitTypes
}

/// Decodes an object whose every key must be known, so a misspelt key is an error rather than a
/// setting that silently does nothing.
private enum StrictKeys {
    static func container<Key: CodingKey & CaseIterable & RawRepresentable>(
        _ decoder: Decoder,
        _: Key.Type,
        named name: String
    ) throws -> KeyedDecodingContainer<Key> where Key.RawValue == String {
        let known = Key.allCases.map(\.rawValue)
        let any = try decoder.container(keyedBy: AnyKey.self)
        if let unknown = any.allKeys.map(\.stringValue).sorted().first(where: { !known.contains($0) }) {
            throw DecodingError.dataCorruptedError(
                forKey: AnyKey(stringValue: unknown),
                in: any,
                debugDescription: "\(name) has no key '\(unknown)'; it knows \(known.joined(separator: ", "))."
            )
        }
        return try decoder.container(keyedBy: Key.self)
    }
}

private struct AnyKey: CodingKey {
    let stringValue: String
    var intValue: Int? {
        nil
    }

    init(stringValue: String) {
        self.stringValue = stringValue
    }

    init?(intValue _: Int) {
        nil
    }
}
