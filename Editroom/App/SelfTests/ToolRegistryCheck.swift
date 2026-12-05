import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: the tool registry.
extension SelfTest {
    /// Every tool is registered once, under a name, with a schema whose required arguments it declares; arguments are
    /// checked against that schema before a tool runs.
    @MainActor static func toolRegistryCheck() -> Bool {
        let names = MCPTools.all.map { $0.toolName }
        let unique = !names.contains("") && Set(names).count == names.count && MCPTools.registry.count == names.count
        let undeclared = MCPTools.all.filter { t in
            let schema = t.definition["inputSchema"] as? [String: Any] ?? [:]
            let props = schema["properties"] as? [String: Any] ?? [:]
            return (schema["required"] as? [String] ?? []).contains { props[$0] == nil }
        }.map { $0.toolName }
        let move = MCPTools.registry["move_clip"]!.definition
        let transition = MCPTools.registry["set_transition"]!.definition
        func refused(_ args: [String: Any], _ d: [String: Any]) -> String? {
            do { _ = try MCPTools.checked(args, for: d); return nil } catch { return (error as? MCPToolError)?.message ?? "?" }
        }
        let typo = refused(["clip_id": "x", "start": 1, "trak": "V2"], move)
        let wrongType = refused(["clip_id": "x", "start": "soon"], move)
        let missing = refused(["clip_id": "x"], move)
        let badEnum = refused(["clip_id": "x", "kind": "spin"], transition)
        let boolForNumber = refused(["clip_id": "x", "start": true], move)
        let fine = (try? MCPTools.checked(["clip_id": "x", "start": 2, "track": NSNull()], for: move)).map { $0.count == 2 } ?? false
        let checks = typo?.contains("trak") == true && wrongType != nil && missing?.contains("start") == true
            && badEnum?.contains("dissolve") == true && boolForNumber != nil && fine
        let good = unique && undeclared.isEmpty && checks
        log("TOOL REGISTRY \(good ? "OK" : "FAIL") tools=\(names.count) unique=\(unique) required=\(undeclared.isEmpty) checks=\(checks)" +
            " (undeclared \(undeclared); typo \(typo ?? "accepted"); type \(wrongType ?? "accepted"); missing \(missing ?? "accepted"); enum \(badEnum ?? "accepted"))")
        return good
    }
}
