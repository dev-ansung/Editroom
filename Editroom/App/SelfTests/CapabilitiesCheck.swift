import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: capabilities.
extension SelfTest {
    /// The capability names are unique snake_case words, and get_project reports exactly them.
    @MainActor static func capabilitiesCheck() async -> Bool {
        let names = MCPTools.capabilities
        let wellFormed = !names.isEmpty && Set(names).count == names.count
            && names.allSatisfy { $0.range(of: "^[a-z][a-z_]*$", options: .regularExpression) != nil }
        let m = EditorModel()
        m.load(Project(), url: nil)
        let content = try? await MCPTools.call("get_project", [:], model: m, client: nil, draft: nil)
        let text = content?.first?["text"] as? String
        let reported = text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["capabilities"] as? [String]
        let good = wellFormed && reported == names
        log("CAPABILITIES \(good ? "OK" : "FAIL") wellFormed=\(wellFormed) reported=\(reported.map { "\($0)" } ?? "nil")")
        return good
    }
}
