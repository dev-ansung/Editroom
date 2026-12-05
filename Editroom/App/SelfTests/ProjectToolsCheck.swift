import AppKit
import Foundation
import AVFoundation
import VideoToolbox

/// Self-test: project tools.
extension SelfTest {
    /// new_project, open_project and save_project {path}: a new project opens in a tab of its own and comes to the
    /// front at its size; it can't be saved without a path, saves to one, never over another file or to a relative
    /// path, and opening it again brings its tab back to the front.
    @MainActor static func projectToolsCheck() async -> Bool {
        let workspace = Workspace.shared
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("editroom-projects-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func call(_ name: String, _ args: [String: Any] = [:]) async -> ([String: Any]?, String?) {
            do {
                let out = try await MCPTools.call(name, args, model: workspace.active, client: nil)
                let text = out.first?["text"] as? String ?? ""
                return ((try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any], nil)
            } catch {
                return (nil, (error as? MCPToolError)?.message ?? "\(error)")
            }
        }
        let first = workspace.active, tabs = workspace.tabs.count
        let (made, _) = await call("new_project", ["width": 1080, "height": 1920, "fps": 30.0])
        let fresh = workspace.active
        let opened = fresh !== first && workspace.tabs.count == tabs + 1 && made?["width"] as? Int == 1080
            && fresh.project.width == 1080 && fresh.project.height == 1920 && fresh.project.fps == 30
        let (_, noPath) = await call("save_project")
        let (_, relative) = await call("save_project", ["path": "cut.room"])
        let other = dir.appendingPathComponent("other.room")
        try? Data("{}".utf8).write(to: other)
        let (_, taken) = await call("save_project", ["path": other.path])
        let target = dir.appendingPathComponent("cut")
        let (saved, _) = await call("save_project", ["path": target.path])
        let savedPath = target.appendingPathExtension("room").path
        let savedOK = saved?["saved"] as? String == savedPath && FileManager.default.fileExists(atPath: savedPath)
            && fresh.fileURL?.path == savedPath && !fresh.isDirty
            && (try? Data(contentsOf: other)) == Data("{}".utf8)
        let (again, againError) = await call("save_project")
        _ = await call("new_project")
        let (reopened, _) = await call("open_project", ["path": savedPath])
        let back = workspace.active === fresh && reopened?["path"] as? String == savedPath
        let (_, notProject) = await call("open_project", ["path": other.deletingPathExtension().appendingPathExtension("txt").path])
        let refused = noPath != nil && relative != nil && taken != nil && notProject != nil && againError == nil && again?["saved"] as? String == savedPath
        let good = opened && savedOK && refused && back
        log("PROJECT TOOLS \(good ? "OK" : "FAIL") opened=\(opened) saved=\(savedOK) refused=\(refused) back=\(back)\(good ? "" : " (\([noPath, relative, taken, notProject, againError].map { $0 ?? "-" }.joined(separator: " | ")))")")
        return good
    }
}
