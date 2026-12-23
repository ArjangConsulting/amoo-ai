import Foundation
import StudioProtocol

/// Retain the effective plan and warnings with tool artifacts, outside test source directories.
///
/// `refusedSteps` are the parts a flow extension could not write, which `--allow-incomplete` let
/// through; the key is left out when there are none.
func writeGenerationProvenance(
    plan: StudioAuthoredTest,
    sourcePath: String,
    generatedFile: URL,
    refusedSteps: [RefusedExtensionStep] = []
) throws {
    struct Provenance: Encodable {
        let sourcePlan: String
        let effectivePlan: StudioAuthoredTest
        let refusedSteps: [RefusedExtensionStep]?

        enum CodingKeys: String, CodingKey {
            case sourcePlan, effectivePlan
            case refusedSteps = "refused_steps"
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(Provenance(
        sourcePlan: sourcePath,
        effectivePlan: plan,
        refusedSteps: refusedSteps.isEmpty ? nil : refusedSteps
    ))
    let directory = URL(fileURLWithPath: sourcePath).deletingLastPathComponent().appendingPathComponent("provenance")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try data.write(
        to: directory.appendingPathComponent(generatedFile.lastPathComponent + ".provenance.json"),
        options: .atomic
    )
}
