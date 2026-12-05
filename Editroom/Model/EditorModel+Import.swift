import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Importing media and syncing folders on disk.
extension EditorModel {
    // MARK: Import

    static var importTypes: [UTType] { MediaFolder.types }

    func showImportPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = Self.importTypes
        panel.prompt = "Import"
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }

    /// `offerMatch` asks about matching the sequence to the first video; off for imports by an agent.
    /// A folder brings in everything in it (and in the folders inside it) and stays linked to it: the Media
    /// panel shows it as a folder, and files added to it later come in too.
    func importFiles(_ urls: [URL], offerMatch offer: Bool = true, then completion: (([MediaAsset]) -> Void)? = nil) {
        guard !urls.isEmpty else { return }
        importCount += 1
        Task {
            var files: [String] = []
            var linked: [MediaFolder] = []
            var opened: String?
            for url in urls {
                let path = url.standardizedFileURL.path
                let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                if MediaFolder.isFolder(path), !isPackage {
                    let (folder, nested) = linkFolder(path)
                    if let folder { linked.append(folder); importingFolders.insert(folder.id) }
                    if nested { opened = path }
                    files += await Task.detached { MediaFolder.mediaFiles(in: path) }.value.filter { !project.isHidden($0) }
                } else {
                    // Brought in by hand: no longer left out of its folder.
                    project.hiddenMedia?.removeAll { MediaFolder.contains($0, path) }
                    files.append(path)
                }
            }
            importCount += files.count
            importCount -= 1
            var imported: [MediaAsset] = []
            var failed: [String] = []
            for path in files {
                defer { importCount -= 1 }
                if let existing = project.assets.first(where: { $0.path == path }) {
                    imported.append(existing)
                    continue
                }
                guard !pendingImports.contains(path) else { continue }
                pendingImports.insert(path)
                defer { pendingImports.remove(path) }
                if var asset = await media.importFile(URL(fileURLWithPath: path)) {
                    asset.bookmark = Bookmark.make(path)
                    project.assets.append(asset)
                    isDirty = true
                    imported.append(asset)
                    if offer { offerMatch(asset) }
                } else {
                    // Not tried again when its folder is next looked at.
                    unreadable.insert(path)
                    failed.append(URL(fileURLWithPath: path).lastPathComponent)
                }
            }
            for f in linked { importingFolders.remove(f.id) }
            let before = project.folders
            project.pruneFolders(keeping: importingFolders)
            for f in linked where project.folders?.contains(where: { $0.id == f.id }) != true {
                importError = "There's no media in “\(f.name)”."
            }
            if project.folders != before { objectWillChange.send() }
            if !failed.isEmpty {
                let hint = FFmpeg.binary == nil ? " Install ffmpeg to import formats macOS can't decode." : ""
                let shown = failed.prefix(8).joined(separator: ", ") + (failed.count > 8 ? " and \(failed.count - 8) more" : "")
                importError = "Couldn't import " + shown + "." + hint
            }
            // Brought in by hand (not by an agent, or found in a linked folder): shown where it sits in Media,
            // picked and scrolled to, so it's clear what came in.
            if offer { showImported(imported, folders: linked, opened: opened) }
            completion?(imported)
        }
    }

    /// Nothing picked in Media (after a drop on the timeline, say: the new clips there are what's picked).
    func clearMediaPicks() {
        mediaSelection = []
        folderSelection = []
        incomingSelection = []
    }

    /// The library item behind the clip selected on the timeline (the first, if several), for Reveal in Media.
    var revealableAsset: MediaAsset? {
        project.clips.filter { selection.contains($0.id) }.sorted { $0.start < $1.start }
            .lazy.compactMap { $0.assetID.flatMap { self.project.asset($0) } }.first
    }

    /// Reveal in Media (⇧F, as Final Cut's Reveal in Browser): the clip's file is opened in Media, in its folder,
    /// picked and scrolled to. The timeline's selection is left as it is.
    func revealInMedia(_ clipID: UUID? = nil) {
        let asset = clipID.flatMap { project.clip($0)?.assetID }.flatMap { project.asset($0) } ?? revealableAsset
        guard let asset else { return }
        mediaFolder = MediaTree(project).folder(of: asset)
        mediaSelection = [asset.id]
        folderSelection = []
        incomingSelection = []
        mediaAnchor = .asset(asset.id)
        mediaReveal = MediaReveal(target: .asset(asset.id))
    }

    /// Opens the folder an import landed in, picks what came in and asks the Media panel to scroll to it: a new
    /// linked folder's tile, or the files (those in the same folder as the first, when they're spread out).
    private func showImported(_ assets: [MediaAsset], folders: [MediaFolder], opened: String?) {
        // Not while the mouse is down (a file that came in first, grabbed and being dragged while the rest
        // were still coming): opening its folder or scrolling would move it out from under the pointer, and the drag
        // would be lost.
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let tree = MediaTree(project)
        if let opened, tree.exists(opened) {
            mediaFolder = opened
            mediaSelection = []
            folderSelection = []
            return
        }
        let roots = folders.filter { f in project.folders?.contains { $0.id == f.id } == true }
        if let first = roots.first {
            mediaFolder = nil
            mediaSelection = Set(assets.filter { tree.folder(of: $0) == nil }.map(\.id))
            folderSelection = Set(roots.map(\.path))
            mediaAnchor = .folder(first.path)
            mediaReveal = MediaReveal(target: .folder(first.path))
            return
        }
        guard let a = assets.first(where: { project.asset($0.id) != nil }) else { return }
        let place = tree.folder(of: a)
        mediaFolder = place
        mediaSelection = Set(assets.filter { tree.folder(of: $0) == place }.map(\.id))
        folderSelection = []
        mediaAnchor = .asset(a.id)
        mediaReveal = MediaReveal(target: .asset(a.id))
    }

    /// Starts following a folder brought in whole. Returns the new linked folder, or nil when it's already
    /// inside one (`nested`). Linked folders inside it become part of it.
    private func linkFolder(_ path: String) -> (MediaFolder?, nested: Bool) {
        // Everything left out of it comes back: it was brought in again on purpose.
        project.hiddenMedia?.removeAll { MediaFolder.contains(path, $0) || MediaFolder.contains($0, path) }
        if project.hiddenMedia?.isEmpty == true { project.hiddenMedia = nil }
        if project.linkedFolder(holding: path) != nil { return (nil, true) }
        let folder = MediaFolder(path: path, bookmark: Bookmark.make(path))
        var list = (project.folders ?? []).filter { !MediaFolder.contains(path, $0.path) }
        list.append(folder)
        project.folders = list
        isDirty = true
        return (folder, false)
    }

    // MARK: Folders on disk

    /// Brings the Media panel up to date with the disk: linked folders and files that were renamed or
    /// moved on their drive are followed, and files added to linked folders come in. Run when Editroom
    /// comes back to the front, when a project opens, and from Reload Folder from Disk.
    func syncFolders() async {
        guard !syncingFolders else { return }
        syncingFolders = true
        defer { syncingFolders = false }
        var p = project
        var moved = Set<UUID>()
        for f in p.folders ?? [] where !MediaFolder.isFolder(f.path) {
            guard let now = Bookmark.resolve(f.bookmark), MediaFolder.isFolder(now) else { continue }
            moved.formUnion(p.assets.filter { MediaFolder.contains(f.path, $0.path) }.map(\.id))
            p.movePaths(from: f.path, to: now)
        }
        for i in p.assets.indices where !FileManager.default.fileExists(atPath: p.assets[i].path) {
            guard let now = Bookmark.resolve(p.assets[i].bookmark), now != p.assets[i].path else { continue }
            // Renamed: the new name shows, unless it was given a name of its own.
            let wasNamed = URL(fileURLWithPath: p.assets[i].path).deletingPathExtension().lastPathComponent
            if p.assets[i].name == wasNamed { p.assets[i].name = URL(fileURLWithPath: now).deletingPathExtension().lastPathComponent }
            p.assets[i].path = now
            moved.insert(p.assets[i].id)
        }
        if p.assets != project.assets || p.folders != project.folders || p.hiddenMedia != project.hiddenMedia {
            commitLive()
            project.assets = p.assets
            project.folders = p.folders
            project.hiddenMedia = p.hiddenMedia
            isDirty = true
            if let open = mediaFolder, !MediaTree(project).exists(open) { mediaFolder = nil }
        }
        if !moved.isEmpty { await reopenMedia(moved) }
        // Replaced with the same name in another format (beach.mp4 deleted, beach.mov saved beside it): the item takes
        // the new file, keeping its clips, as Locate would. Only when that one file is the obvious match.
        await adoptReplacements()
        // Deleted from a linked folder on disk (or put in the Trash) and not used on the timeline: gone from Media too,
        // as from the folder. Used ones stay, shown missing, so the edit doesn't lose a clip without a word. (The
        // folder itself has to be there: a whole linked folder gone is found again with Locate.)
        let used = Set(project.clips.compactMap(\.assetID))
        let gone = Set(project.assets.filter { a in
            !used.contains(a.id) && !FileManager.default.fileExists(atPath: a.path)
                && project.linkedFolder(holding: a.path).map { MediaFolder.isFolder($0.path) } == true
        }.map(\.id))
        if !gone.isEmpty {
            commitLive()
            project.assets.removeAll { gone.contains($0.id) }
            droppedFromDisk.formUnion(gone)
            mediaSelection.subtract(gone)
            isDirty = true
            if let open = mediaFolder, !MediaTree(project).exists(open) {
                let tree = MediaTree(project)
                var up: String? = open
                while let u = up, !tree.exists(u) { up = tree.root(of: u) == nil ? nil : (u as NSString).deletingLastPathComponent }
                mediaFolder = up
            }
        }
        var added: [URL] = []
        for f in project.folders ?? [] where MediaFolder.isFolder(f.path) {
            let path = f.path
            let files = await Task.detached { MediaFolder.mediaFiles(in: path) }.value
            let have = Set(project.assets.map(\.path))
            added += files.filter { !have.contains($0) && !project.isHidden($0) && !pendingImports.contains($0) && !unreadable.contains($0) }
                .map { URL(fileURLWithPath: $0) }
        }
        if !added.isEmpty { importFiles(added, offerMatch: false) }
    }

    /// While another app writes files it promised (Photos fetching from iCloud): the Media spinner shows.
    func beginWaitingForFiles() { importCount += 1 }
    func endWaitingForFiles() { importCount = max(0, importCount - 1) }

    /// A library item's file is somewhere else now (moved by Editroom itself).
    func repointAsset(at i: Int, to path: String) {
        project.assets[i].path = path
        project.assets[i].bookmark = Bookmark.make(path)
    }

    /// Items whose files were moved by Editroom itself (held copies going beside a newly saved project).
    func reopenMovedMedia(_ ids: Set<UUID>) async { await reopenMedia(ids) }

    /// Items whose file is gone, with exactly one media file of the same name (another extension) beside where it was,
    /// that nothing else in the project uses: pointed at that file. Undo history is kept (the library isn't undone).
    func adoptReplacements() async {
        let fm = FileManager.default
        let used = Set(project.assets.map(\.path))
        var taken = Set<String>()
        for old in project.assets where !fm.fileExists(atPath: old.path) {
            let gone = URL(fileURLWithPath: old.path)
            let dir = gone.deletingLastPathComponent()
            let stem = gone.deletingPathExtension().lastPathComponent.lowercased()
            guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { continue }
            let matches = names.map { dir.appendingPathComponent($0) }.filter { u in
                u.deletingPathExtension().lastPathComponent.lowercased() == stem && u.pathExtension.lowercased() != gone.pathExtension.lowercased()
                    && MediaFolder.isMedia(u) && !used.contains(u.standardizedFileURL.path) && !taken.contains(u.standardizedFileURL.path)
            }
            guard matches.count == 1, let url = matches.first,
                  var fresh = await media.importFile(url, replacing: old),
                  let i = project.assets.firstIndex(where: { $0.id == old.id }) else { continue }
            taken.insert(url.standardizedFileURL.path)
            fresh.bookmark = Bookmark.make(fresh.path)
            fresh.relativePath = nil
            commitLive()
            project.assets[i] = fresh
            isDirty = true
            mutate { $0.fitClips(toMedia: [old.id]) }
        }
        objectWillChange.send()
        setNeedsRebuild()
    }

    /// Opens items again at their new place on disk (after a rename or a move).
    private func reopenMedia(_ ids: Set<UUID>) async {
        for id in ids {
            guard let old = project.asset(id), FileManager.default.fileExists(atPath: old.path),
                  var fresh = await media.importFile(URL(fileURLWithPath: old.path), replacing: old),
                  let i = project.assets.firstIndex(where: { $0.id == id }) else { continue }
            fresh.bookmark = Bookmark.make(fresh.path)
            fresh.relativePath = old.relativePath
            project.assets[i] = fresh
        }
        sourcePreview.clear()
        objectWillChange.send()
        setNeedsRebuild()
    }

    /// Asks where a linked folder that's gone missing is now; everything in it is found there.
    func locateFolder(_ id: UUID) {
        guard let f = project.folders?.first(where: { $0.id == id }) else { return }
        let panel = NSOpenPanel()
        panel.message = "Locate the folder “\(f.name)”"
        panel.prompt = "Locate"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await relinkFolder(f.path, to: url.standardizedFileURL.path)
            if !missingAssets.isEmpty { offerToLocateMissing() }
        }
    }

    /// Points a linked folder, and everything in it, at where it is now.
    func relinkFolder(_ old: String, to new: String) async {
        commitLive()
        let ids = Set(project.assets.filter { MediaFolder.contains(old, $0.path) }.map(\.id))
        project.movePaths(from: old, to: new)
        if let i = project.folders?.firstIndex(where: { $0.path == new }) { project.folders?[i].bookmark = Bookmark.make(new) }
        isDirty = true
        if let open = mediaFolder, MediaFolder.contains(old, open) { mediaFolder = new + open.dropFirst(old.count) }
        await reopenMedia(ids)
        await syncFolders()
    }

    /// Reload Folder from Disk: follows renames and moves, brings in new files, and opens everything in the
    /// folder again as it is on disk now.
    func reloadFolder(_ folder: String) async {
        await syncFolders()
        let ids = Set(MediaTree(project).assets(under: folder, of: project.assets).map(\.id))
        await reloadMedia(ids)
    }

    /// Takes a folder in the Media panel out of the project, with everything in it (the files stay on disk).
    func removeFolder(_ folder: String) { removeAssets([], folders: [folder]) }

    /// Asked once, on the first video brought into a project: adopt its frame size and rate?
    private func offerMatch(_ asset: MediaAsset) {
        guard asset.kind == .video, !project.settingsLocked, asset.width > 0, asset.height > 0 else { return }
        let fps = Self.standardFPS(asset.fps)
        project.settingsLocked = true
        if asset.width == project.width, asset.height == project.height, fps == project.fps { return }
        let alert = EditroomAlert()
        alert.messageText = "Match the sequence to “\(asset.name)”?"
        alert.informativeText = "\(asset.width) × \(asset.height) · \(InspectorView.fpsLabel(fps))\nThe sequence is currently \(project.width) × \(project.height) · \(InspectorView.fpsLabel(project.fps))."
        alert.addButton(withTitle: "Match")
        // Esc keeps the sequence as it is.
        alert.addButton(withTitle: "Keep Current").keyEquivalent = "\u{1b}"
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        mutate { p in
            p.width = asset.width
            p.height = asset.height
            p.fps = fps
        }
    }

    /// Prompts sent with Magic in this project, newest first.
    var magicHistory: [MagicHistory.Entry] { project.magicHistory ?? [] }

    /// Keeps a prompt just sent with Magic in the project. Not an undoable edit.
    func addMagicPrompt(_ text: String, tab: MagicAgent.Tab) {
        guard let list = MagicHistory.adding(text, tab: tab, to: magicHistory) else { return }
        project.magicHistory = list
        isDirty = true
    }

    /// Remembers where exports go. Not an undoable edit.
    func setExportTarget(name: String, directory: String) {
        guard project.exportName != name || project.exportDir != directory else { return }
        project.exportName = name
        project.exportDir = directory
        isDirty = true
    }

    /// Renders the frame under the playhead, for previews.
    func snapshot(at time: Double? = nil) async -> NSImage? {
        await snapshot(of: project, at: time ?? playhead)
    }

    /// Renders a frame of any version of the project (an agent's Magic draft, say).
    func snapshot(of p: Project, at time: Double) async -> NSImage? {
        let scale = min(1, 640 / CGFloat(max(p.width, p.height)))
        let size = CGSize(width: max(2, (CGFloat(p.width) * scale / 2).rounded() * 2),
                          height: max(2, (CGFloat(p.height) * scale / 2).rounded() * 2))
        guard let built = CompositionBuilder.build(project: p, media: media, renderSize: size, includeAudio: false) else { return nil }
        let generator = AVAssetImageGenerator(asset: built.composition)
        generator.videoComposition = built.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        // An HDR project's frame as SDR: these go to AI apps and images, which expect it.
        if p.isHDR, #available(macOS 15, *) { generator.dynamicRangePolicy = .forceSDR }
        let t = min(max(0, time), max(0, built.duration - 1 / p.fps))
        guard let cg = try? await generator.image(at: CompositionBuilder.time(t)).image else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }

    /// A click on a Media panel item. `order` is the items as shown, for ⇧-click ranges.
    func clickMedia(_ id: MediaPick, in order: [MediaPick]) {
        let flags = NSEvent.modifierFlags
        var picked = Set(mediaSelection.map(MediaPick.asset)).union(folderSelection.map(MediaPick.folder))
            .union(incomingSelection.map(MediaPick.incoming))
        if flags.contains(.shift), let anchor = mediaAnchor, let a = order.firstIndex(of: anchor), let b = order.firstIndex(of: id) {
            picked = Set(order[min(a, b)...max(a, b)])
        } else if flags.contains(.command) {
            if picked.contains(id) { picked.remove(id) } else { picked.insert(id) }
            mediaAnchor = id
        } else {
            picked = [id]
            mediaAnchor = id
        }
        mediaSelection = Set(picked.compactMap { if case .asset(let a) = $0 { a } else { nil } })
        folderSelection = Set(picked.compactMap { if case .folder(let f) = $0 { f } else { nil } })
        incomingSelection = Set(picked.compactMap { if case .incoming(let i) = $0 { i } else { nil } })
        // One thing selected at a time: Delete then means these.
        selection = []
        // Out of the search field, so Delete reaches the editor rather than the text.
        if NSApp.keyWindow?.firstResponder is NSText { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    func removeAsset(_ id: UUID) { removeAssets([id]) }

    /// Takes items out of the project (the files stay where they are), with any clips that use them.
    /// One undo brings them all back. Asks first when that would take clips off the timeline.
    /// `folders`: whole folders in the Media panel going too, with everything in them.
    func removeAssets(_ picked: Set<UUID>, folders: Set<String> = []) {
        let tree = MediaTree(project)
        let inFolders = Set(folders.flatMap { tree.assets(under: $0, of: project.assets).map(\.id) })
        // Items picked on their own (not in a folder that's going).
        let loose = picked.subtracting(inFolders)
        let ids = loose.union(inFolders)
        if ids.isEmpty {
            // Folders with nothing in them (missing ones, say): just let go.
            guard !folders.isEmpty else { return }
            project.folders?.removeAll { folders.contains($0.path) }
            project.pruneFolders(keeping: importingFolders)
            isDirty = true
            folderSelection.subtract(folders)
            objectWillChange.send()
            return
        }
        let used = project.clips.filter { $0.assetID.map(ids.contains) == true }
        // A video and its linked sound count as one clip, as they look on the timeline.
        let clipCount = Set(used.map { $0.linkID ?? $0.id }).count
        if !used.isEmpty {
            let names = project.assets.filter { loose.contains($0.id) }.map(\.name) + folders.map { tree.name($0) }
            let alert = EditroomAlert()
            alert.messageText = names.count == 1
                ? (folders.isEmpty ? "Delete “\(names[0])”?" : "Delete the folder “\(names[0])”?")
                : "Delete \(names.count) items?"
            alert.informativeText = "\(clipCount) clip\(clipCount == 1 ? " on the timeline uses" : "s on the timeline use") \(names.count == 1 ? "it" : "them") and will be deleted too. The files stay on your Mac, and Undo brings everything back."
            alert.addButton(withTitle: "Delete")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let importing = importingFolders
        mutate { p in
            // Files in a linked folder are left out of it from now on, so they don't come back.
            var hidden = p.hiddenMedia ?? []
            for folder in folders {
                if p.folders?.contains(where: { $0.path == folder }) == true {
                    p.folders?.removeAll { $0.path == folder }
                } else {
                    hidden.append(folder)
                }
            }
            hidden += p.assets.filter { loose.contains($0.id) && p.linkedFolder(holding: $0.path) != nil }.map(\.path)
            p.hiddenMedia = hidden.isEmpty ? nil : hidden
            p.clips.removeAll { $0.assetID.map(ids.contains) == true }
            p.assets.removeAll { ids.contains($0.id) }
            p.pruneFolders(keeping: importing)
        }
        mediaSelection.subtract(ids)
        folderSelection = folderSelection.filter { f in !folders.contains { MediaFolder.contains($0, f) } }
        if let open = mediaFolder, !MediaTree(project).exists(open) {
            // Back up to the nearest folder that's still there.
            let tree = MediaTree(project)
            var up: String? = open
            while let u = up, !tree.exists(u) { up = tree.root(of: u) == nil ? nil : (u as NSString).deletingLastPathComponent }
            mediaFolder = up
        }
        selection = selection.filter { project.clip($0) != nil }
    }

    /// Delete: the picked Media panel items if there are any, otherwise what's selected on the timeline.
    func deleteSelected(ripple: Bool = false) {
        // Picked placeholders: their imports are cancelled. Media's picks come before the timeline's, as ever.
        let cancelling = incomingSelection
        if !cancelling.isEmpty { cancelIncoming(cancelling) }
        if !mediaSelection.isEmpty || !folderSelection.isEmpty {
            removeAssets(mediaSelection, folders: folderSelection)
        } else if cancelling.isEmpty {
            deleteSelection(ripple: ripple)
        }
    }
}
