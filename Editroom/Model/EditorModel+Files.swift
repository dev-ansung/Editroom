import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Project files, opening, saving and recent projects.
extension EditorModel {
    // MARK: Files

    /// Before the project is closed (another opened, a new one, or quitting). With Auto-save on, a saved project
    /// is already on disk; untitled work asks before it's thrown away. With it off, any unsaved changes ask to be saved.
    func confirmDiscard(quitting: Bool = false) -> Bool {
        if Self.autosaves {
            // Quitting keeps untitled work in the recovery copy, which reopens next time.
            guard !quitting, isDirty, !project.clips.isEmpty else { return true }
            if fileURL != nil { autosaveNow(); return true }
            let alert = EditroomAlert()
            alert.messageText = "Discard unsaved changes?"
            alert.informativeText = "Your changes to “\(title)” will be lost."
            alert.addButton(withTitle: "Discard")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
            dropUnsaved()
            return true
        }
        commitLive()
        guard isDirty, !(project.clips.isEmpty && project.assets.isEmpty) else { return true }
        let alert = EditroomAlert()
        alert.messageText = "Save changes to “\(title)”?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let dont = alert.addButton(withTitle: "Don't Save")
        dont.keyEquivalent = "d"
        dont.keyEquivalentModifierMask = .command
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            save()
            return !isDirty
        case .alertThirdButtonReturn:
            dropUnsaved()
            return true
        default:
            return false
        }
    }

    /// Projects are saved as `.room`; `.cutplay` is the name from before the app was called Editroom.
    static let projectExtensions = ["room", "cutplay"]
    static func isProjectFile(_ url: URL) -> Bool { projectExtensions.contains(url.pathExtension.lowercased()) }

    /// Files handed to the app from outside: a project opens, anything else is imported.
    /// Files dropped on this tab: a project opens in a tab of its own, anything else is imported here.
    func handleOpen(_ urls: [URL]) {
        for project in urls where Self.isProjectFile(project) { Workspace.shared.open(project) }
        let media = urls.filter { !Self.isProjectFile($0) }
        if !media.isEmpty { importFiles(media) }
        NSApp.activate()
    }

    /// The project is closed, leaving an empty Untitled one in its place (⌘W on the only tab). Unsaved work
    /// asks first, as closing a tab does; returns false if that's cancelled.
    @discardableResult
    func closeProject() -> Bool {
        restoreIfNeeded()
        guard !isBlank else { return true }
        guard confirmDiscard() else { return false }
        load(Project(), url: nil)
        try? FileManager.default.removeItem(at: recoveryURL)
        recoveryFor = nil
        lastRecovered = nil
        lastSession = nil
        return true
    }

    /// File > New: a new tab.
    func newProject() { Workspace.shared.newTab() }

    // MARK: Recent projects

    /// Adds a project to Open Recent. Test launches leave the list alone.
    func noteRecent(_ url: URL) {
        let args = CommandLine.arguments
        guard !args.contains("--selftest"), !args.contains("--open") else { return }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        recentProjects = NSDocumentController.shared.recentDocumentURLs
    }

    func openRecent(_ url: URL) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            importError = "“\(url.lastPathComponent)” can't be found. It may have been moved or deleted."
            return
        }
        Workspace.shared.open(url)
    }

    func clearRecents() {
        NSDocumentController.shared.clearRecentDocuments(nil)
        recentProjects = []
    }

    func openProject() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.projectExtensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Workspace.shared.open(url)
    }

    func save() {
        guard let url = fileURL else { return saveAs() }
        write(to: url)
        noteRecent(url)
    }

    func saveAs() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "room") ?? .json]
        panel.nameFieldStringValue = title + ".room"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(to: url)
    }

    /// Saves to `url` as Save As would, without its panel. False if it couldn't be written.
    @discardableResult
    func save(to url: URL) -> Bool {
        write(to: url)
        guard fileURL == url, !isDirty else { return false }
        noteRecent(url)
        return true
    }

    /// Self-tests: saves as Save As would, without its panel.
    func saveForTest(to url: URL) { write(to: url) }

    func write(to url: URL) {
        commitLive()
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            // Copies dropped from Photos while it was unsaved go beside the project now.
            adoptHeldMedia(projectDir: url.deletingLastPathComponent())
            var saved = project
            saved.stampRelativePaths(projectDir: url.deletingLastPathComponent())
            try encoder.encode(SavedDocument(project: saved)).write(to: url, options: .atomic)
            if fileURL == nil || recoveryFor != nil { try? FileManager.default.removeItem(at: recoveryURL) }
            recoveryFor = nil
            lastRecovered = nil
            fileURL = url
            isDirty = false
            lastSession = url.path
        } catch {
            importError = "Couldn't save to \(url.lastPathComponent)."
        }
    }

    func load(_ p: Project, url: URL?, offerLocate: Bool = false) {
        // Something's open now: what was open last time isn't reopened over it.
        needsRestore = false
        if isPlaying { pause() }
        commitLive()
        undoStack.removeAll()
        redoStack.removeAll()
        redoKnown.removeAll()
        selection = []
        mediaSelection = []
        folderSelection = []
        mediaFolder = nil
        playhead = 0
        // Its files are loading from here: drawn as clips, not as missing, until they're found or aren't.
        media.expect(p.assets)
        // Older projects: bookmarks for files and folders that are where they were.
        var p = p
        for i in p.assets.indices where p.assets[i].bookmark == nil { p.assets[i].bookmark = Bookmark.make(p.assets[i].path) }
        for i in (p.folders ?? []).indices where p.folders![i].bookmark == nil { p.folders![i].bookmark = Bookmark.make(p.folders![i].path) }
        project = p
        fileURL = url
        isDirty = false
        if p.duration > 0 {
            // Fit the entire timeline and its contents on open (and re-fit once the window reports its real width).
            view.needsInitialFit = true
            zoomToFit()
        } else {
            view.needsInitialFit = false
            setView(pps: 80, scrollX: 0)
        }
        fitRows()
        setNeedsRebuild()
        Task {
            let reconverted = await media.restore(p.assets)
            for i in self.project.assets.indices {
                if let path = reconverted[self.project.assets[i].id] { self.project.assets[i].playablePath = path }
            }
            self.objectWillChange.send()
            self.setNeedsRebuild()
            await self.syncFolders()
            // Copies held for an unsaved project that's been left behind.
            if !CommandLine.arguments.contains("--selftest") { self.clearUnusedHeldMedia() }
            if offerLocate, !self.missingAssets.isEmpty { self.offerToLocateMissing() }
        }
    }
}
