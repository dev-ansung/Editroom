import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Missing media and files changed on disk.
extension EditorModel {
    // MARK: Missing media

    /// Library items whose file can't be found.
    var missingAssets: [MediaAsset] {
        project.assets.filter { !FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Points a library item at a new file, then looks in that file's folder for any other missing
    /// items by file name. Returns false when the chosen file can't stand in for the item.
    @discardableResult
    func relink(_ id: UUID, to url: URL) async -> Bool {
        guard let old = project.assets.first(where: { $0.id == id }),
              let fresh = await media.importFile(url, replacing: old),
              let i = project.assets.firstIndex(where: { $0.id == id }) else { return false }
        commitLive()
        var found = fresh
        found.bookmark = Bookmark.make(fresh.path)
        project.assets[i] = found
        // In a linked folder that's gone: the folder is where this file is now, if it's the same place in it.
        if let root = project.linkedFolder(holding: old.path), !MediaFolder.isFolder(root.path) {
            let inside = String(old.path.dropFirst(root.path.count))
            let now = url.standardizedFileURL.path
            if now.hasSuffix(inside) {
                let moved = String(now.dropLast(inside.count))
                if MediaFolder.isFolder(moved) { await relinkFolder(root.path, to: moved) }
            }
        }
        let folder = url.deletingLastPathComponent()
        for other in missingAssets where other.id != id {
            let candidate = folder.appendingPathComponent(URL(fileURLWithPath: other.path).lastPathComponent)
            guard FileManager.default.fileExists(atPath: candidate.path),
                  var found = await media.importFile(candidate, replacing: other),
                  let j = project.assets.firstIndex(where: { $0.id == other.id }) else { continue }
            found.bookmark = Bookmark.make(found.path)
            project.assets[j] = found
        }
        // Undo snapshots still hold the old paths, so they can't be kept.
        undoStack.removeAll()
        redoStack.removeAll()
        redoKnown.removeAll()
        didChange()
        return true
    }

    // MARK: Files changed on disk

    /// Opens again any library files that changed on disk since they were opened (saved over,
    /// re-exported from another app). Run when Editroom comes back to the front. A file still being
    /// written (its size or date still moving) is waited on, and looked at again a little later.
    func reloadChangedMedia() {
        guard !checkingDisk, !media.changedOnDisk(project.assets).isEmpty else { return }
        checkingDisk = true
        Task {
            defer { checkingDisk = false }
            for _ in 0..<60 {
                let changed = media.changedOnDisk(project.assets)
                if changed.isEmpty { return }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let now = media.changedOnDisk(project.assets)
                let settled = Set(changed.filter { now[$0.key] == $0.value }.map(\.key))
                if !settled.isEmpty { await reloadMedia(settled) }
                if settled.count == changed.count { return }
            }
        }
    }

    /// Opens library items' files again as they are on disk now (Reload from Disk). Clips keep their
    /// places and trims; a clip past the end of a file that got shorter is cut to fit (one undo step).
    func reloadMedia(_ ids: Set<UUID>) async {
        let olds = project.assets.filter { ids.contains($0.id) && FileManager.default.fileExists(atPath: $0.path) }
        guard !olds.isEmpty else { return }
        var reloaded = Set<UUID>()
        var described = false
        for old in olds {
            guard let fresh = await media.reload(old),
                  let i = project.assets.firstIndex(where: { $0.id == old.id }) else { continue }
            reloaded.insert(old.id)
            var a = project.assets[i]
            a.playablePath = fresh.playablePath
            a.duration = fresh.duration
            a.width = fresh.width
            a.height = fresh.height
            a.fps = fresh.fps
            a.hasAudio = fresh.hasAudio
            if a != project.assets[i] {
                commitLive()
                project.assets[i] = a
                described = true
            }
        }
        guard !reloaded.isEmpty else { return }
        sourcePreview.clear()
        if described {
            isDirty = true
            mutate { $0.fitClips(toMedia: reloaded) }
        }
        objectWillChange.send()
        setNeedsRebuild()
    }

    /// Asks where a missing item's file is. With `thenOthers`, keeps asking for whatever is still
    /// missing afterwards until everything is found or the panel is cancelled.
    func locate(_ id: UUID, thenOthers: Bool = false) {
        guard let asset = project.assets.first(where: { $0.id == id }) else { return }
        let original = URL(fileURLWithPath: asset.path)
        let panel = NSOpenPanel()
        panel.message = "Locate “\(original.lastPathComponent)”"
        panel.prompt = "Locate"
        panel.allowedContentTypes = Self.importTypes
        panel.allowsOtherFileTypes = true
        panel.nameFieldStringValue = original.lastPathComponent
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            if await relink(id, to: url) {
                if thenOthers, let next = missingAssets.first { locate(next.id, thenOthers: true) }
            } else {
                importError = "“\(url.lastPathComponent)” can't be used in place of “\(original.lastPathComponent)”."
            }
        }
    }

    func offerToLocateMissing() {
        let missing = missingAssets
        guard let first = missing.first else { return }
        // A linked folder that's gone: located once, for everything in it.
        if let f = project.folders?.first(where: { f in !MediaFolder.isFolder(f.path) && missing.contains { MediaFolder.contains(f.path, $0.path) } }) {
            let n = missing.filter { MediaFolder.contains(f.path, $0.path) }.count
            let alert = EditroomAlert()
            alert.messageText = "The folder “\(f.name)” is missing"
            alert.informativeText = "\(n) item\(n == 1 ? " in it can't" : "s in it can't") be found. Locate the folder and everything in it is found again."
            alert.addButton(withTitle: "Locate…")
            alert.addButton(withTitle: "Not Now")
            if alert.runModal() == .alertFirstButtonReturn { locateFolder(f.id) }
            return
        }
        let names = missing.prefix(6).map { URL(fileURLWithPath: $0.path).lastPathComponent }
        let alert = EditroomAlert()
        alert.messageText = missing.count == 1 ? "1 media file is missing" : "\(missing.count) media files are missing"
        alert.informativeText = names.joined(separator: "\n") + (missing.count > names.count ? "\n…" : "")
            + "\n\nLocate one and any others in the same folder are found too."
        alert.addButton(withTitle: "Locate…")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn { locate(first.id, thenOthers: true) }
    }
}
