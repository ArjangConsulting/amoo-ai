import StudioProtocol

/// The context's `codeStyle.maxFileLines`, checked over a finished file.
enum GeneratedFileLength {
    /// `result`, or an error when its file has more lines than the context allows. Every line counts,
    /// blank and comment lines included, as SwiftLint's `file_length` counts them by default.
    static func checked(
        _ result: StudioTestExportResult,
        for test: StudioAuthoredTest
    ) throws -> StudioTestExportResult {
        guard let limit = test.testContext?.codeStyle?.maxFileLines else { return result }
        guard limit >= 1 else {
            throw TestCodeGeneratorError.invalidContextValue(
                key: "codeStyle.maxFileLines", reason: "\(limit) allows no file at all; use 1 or more."
            )
        }
        let pieces = result.source.split(separator: "\n", omittingEmptySubsequences: false)
        // The final newline ends the last line rather than starting another.
        let lines = pieces.last?.isEmpty == true ? pieces.count - 1 : pieces.count
        guard lines <= limit else {
            throw TestCodeGeneratorError.fileTooLong(fileName: result.fileName, lines: lines, limit: limit)
        }
        return result
    }
}
