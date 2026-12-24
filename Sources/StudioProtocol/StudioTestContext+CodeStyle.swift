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
        /// The most lines a generated function may have: in Swift its body, as SwiftLint's
        /// `function_body_length` counts; in Kotlin the whole function from its annotation to its
        /// closing brace, without blank or comment lines, as detekt's `LongMethod` counts. SwiftLint
        /// warns above its value and detekt reports at its threshold, so this is SwiftLint's warning
        /// value (40 → 40) or detekt's threshold − 1 (60 → 59). A longer test method moves runs of whole steps, in
        /// order, into private step functions of the same class (in Swift, of its `private extension`, which
        /// SwiftLint's `type_body_length` does not count), named after the flow's called flow
        /// when a run lies in one, else `steps1()`, `steps2()`, …; each function looks up again the
        /// elements it uses. The body is counted as wrapped to the line limit. Under a Kotlin
        /// `launchWrapper`, the split needs the context's `launchWrapperScope`.
        public var maxBodyLines: Int?
        /// iOS: an element lookup whose type the run proved queries that type (`app.buttons["save"]`)
        /// instead of every element (`app.descendants(matching: .any)["save"]`), so a name that says
        /// `Button` matches a query that checks it. The proof is the step's `toolkit_type` (the exact
        /// `XCUIElement.ElementType` the companion reported), else an `element_type` that stands for
        /// one XCUITest type only (`staticText`, `cell`, `secureTextField`, …; not `button`, which also
        /// covers links and tabs, nor `textField`, which also covers search fields and text views). A
        /// type only the operation implies stays untyped. Off by default: a typed lookup fails when the
        /// app later changes the element's type. Android lookups stay untyped: a Compose test tag and
        /// an Espresso resource id have no typed form.
        public var typedLookups: Bool
        /// The most lines a generated file may have, every line counted, as SwiftLint's `file_length`
        /// counts by default. A longer file is refused, since only the flow's author can say where to
        /// split it: into shorter flows, or with fewer pasted helpers (`useTestCommons`, or bindings to
        /// the repository's own). Checked last, on the wrapped file. Absent, any length is written.
        public var maxFileLines: Int?
        /// Swift: a wrapped array or dictionary literal ends its last entry with a comma, as SwiftLint's
        /// `trailing_comma` asks under `mandatory_comma: true`. Off by default, since the rule's default
        /// rejects that comma. Only a literal `maxLineLength` wraps, or one in a helper amoo pastes, is
        /// affected, and it does nothing without that key. Function calls never take the comma; wrapped Kotlin always
        /// has it.
        public var trailingCommas: Bool
        /// The most characters a name the generator makes up may have: an element local or a step
        /// function, in Swift and Kotlin, as SwiftLint's `identifier_name` limits (its default warns
        /// above 40). A longer name loses whole words from before its role word, so
        /// `monthlyNewsletterStatusButton` keeps `Button`; a number that tells two names apart fits
        /// within the limit. At least 20. Names the context or an extension supplies, and the class and
        /// test names, which come from the test's own name, are never shortened.
        public var maxIdentifierLength: Int?

        public init(
            maxLineLength: Int? = nil,
            explicitTypes: Bool = false,
            maxBodyLines: Int? = nil,
            typedLookups: Bool = false,
            maxFileLines: Int? = nil,
            trailingCommas: Bool = false,
            maxIdentifierLength: Int? = nil
        ) {
            self.maxLineLength = maxLineLength
            self.explicitTypes = explicitTypes
            self.maxBodyLines = maxBodyLines
            self.typedLookups = typedLookups
            self.maxFileLines = maxFileLines
            self.trailingCommas = trailingCommas
            self.maxIdentifierLength = maxIdentifierLength
        }

        public init(from decoder: Decoder) throws {
            let container = try StrictKeys.container(decoder, CodeStyleKey.self, named: "codeStyle")
            maxLineLength = try container.decodeIfPresent(Int.self, forKey: .maxLineLength)
            explicitTypes = try container.decodeIfPresent(Bool.self, forKey: .explicitTypes) ?? false
            maxBodyLines = try container.decodeIfPresent(Int.self, forKey: .maxBodyLines)
            typedLookups = try container.decodeIfPresent(Bool.self, forKey: .typedLookups) ?? false
            maxFileLines = try container.decodeIfPresent(Int.self, forKey: .maxFileLines)
            trailingCommas = try container.decodeIfPresent(Bool.self, forKey: .trailingCommas) ?? false
            maxIdentifierLength = try container.decodeIfPresent(Int.self, forKey: .maxIdentifierLength)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodeStyleKey.self)
            try container.encodeIfPresent(maxLineLength, forKey: .maxLineLength)
            if explicitTypes {
                try container.encode(explicitTypes, forKey: .explicitTypes)
            }
            try container.encodeIfPresent(maxBodyLines, forKey: .maxBodyLines)
            if typedLookups {
                try container.encode(typedLookups, forKey: .typedLookups)
            }
            try container.encodeIfPresent(maxFileLines, forKey: .maxFileLines)
            if trailingCommas {
                try container.encode(trailingCommas, forKey: .trailingCommas)
            }
            try container.encodeIfPresent(maxIdentifierLength, forKey: .maxIdentifierLength)
        }
    }

    /// How a generated XCUITest names its element variables' type suffix. Absent, names keep today's
    /// suffixes.
    struct ElementNaming: Codable, Equatable, Sendable {
        /// Recorded element type (`textField`, `button`, `staticText`, …) to the suffix word a name ends
        /// with, overriding the default for that type only.
        public var suffixes: [String: String]
        /// Every element variable ends in a suffix, also one named from a label or text, which has none
        /// by default. The word comes from the recorded type, then the lookup's typed query, then
        /// `fallbackSuffix`.
        public var alwaysSuffix: Bool
        /// The suffix when nothing names a type. Defaults to `View`.
        public var fallbackSuffix: String?

        public init(suffixes: [String: String] = [:], alwaysSuffix: Bool = false, fallbackSuffix: String? = nil) {
            self.suffixes = suffixes
            self.alwaysSuffix = alwaysSuffix
            self.fallbackSuffix = fallbackSuffix
        }

        public init(from decoder: Decoder) throws {
            let container = try StrictKeys.container(decoder, ElementNamingKey.self, named: "elementNaming")
            suffixes = try container.decodeIfPresent([String: String].self, forKey: .suffixes) ?? [:]
            alwaysSuffix = try container.decodeIfPresent(Bool.self, forKey: .alwaysSuffix) ?? false
            fallbackSuffix = try container.decodeIfPresent(String.self, forKey: .fallbackSuffix)
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: ElementNamingKey.self)
            if !suffixes.isEmpty {
                try container.encode(suffixes, forKey: .suffixes)
            }
            if alwaysSuffix {
                try container.encode(alwaysSuffix, forKey: .alwaysSuffix)
            }
            try container.encodeIfPresent(fallbackSuffix, forKey: .fallbackSuffix)
        }
    }
}

private enum CodeStyleKey: String, CodingKey, CaseIterable {
    case maxLineLength, explicitTypes, maxBodyLines, typedLookups, maxFileLines, trailingCommas, maxIdentifierLength
}

private enum ElementNamingKey: String, CodingKey, CaseIterable {
    case suffixes, alwaysSuffix, fallbackSuffix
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
