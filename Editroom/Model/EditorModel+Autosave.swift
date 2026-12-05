import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

/// Autosave, recovery, opening and background tabs.
extension EditorModel {
    /// Unsaved work on an untitled project is kept here, and reopened on the next launch (one for each tab).
    var recoveryURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Editroom/Recovery", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Test launches (`--open`, `--selftest`) keep theirs apart, so they never touch a real tab's.
        let args = CommandLine.arguments
        if args.contains("--open") || args.contains("--selftest") { return dir.appendingPathComponent("Untitled (test).room") }
        return dir.appendingPathComponent(slot.isEmpty ? "Untitled.room" : "Untitled \(slot).room")
    }

    /// This tab's own name for a setting it keeps between launches.
    private func slotKey(_ key: String) -> String { slot.isEmpty ? key : key + "." + slot }

    /// What to reopen at launch: a project file's path, or "untitled" for the recovery copy.
    var lastSession: String? {
        get { UserDefaults.standard.string(forKey: slotKey("lastSession")) }
        set {
            guard !CommandLine.arguments.contains("--open"), !CommandLine.arguments.contains("--selftest") else { return }
            UserDefaults.standard.set(newValue, forKey: slotKey("lastSession"))
        }
    }

    /// The tab is closed for good: what it kept for next time goes.
    func forgetSlot() {
        try? FileManager.default.removeItem(at: recoveryURL)
        UserDefaults.standard.removeObject(forKey: slotKey("lastSession"))
        UserDefaults.standard.removeObject(forKey: slotKey("recoveryFor"))
        autosaveTimer?.invalidate()
        autosaveTimer = nil
    }

    /// Settings > General > Auto-save. On (the default), a saved project is written in place as you edit.
    /// Off, the project file changes only on Save; edits still go to the recovery copy, so a crash loses nothing.
    static let autosaveKey = "autosave"
    static var autosaves: Bool { UserDefaults.standard.object(forKey: autosaveKey) as? Bool ?? true }
    /// The project file the recovery copy holds unsaved changes to, when Auto-save is off.
    var recoveryFor: String? {
        get { UserDefaults.standard.string(forKey: slotKey("recoveryFor")) }
        set {
            guard !CommandLine.arguments.contains("--open"), !CommandLine.arguments.contains("--selftest") else { return }
            UserDefaults.standard.set(newValue, forKey: slotKey("recoveryFor"))
        }
    }

    /// Two seconds after the last change, and never in the middle of a drag: a saved project is
    /// saved in place (or, with Auto-save off, kept in the recovery copy), and untitled work goes to the recovery copy.
    /// Encodes and writes atomically on a background queue so Dropbox/iCloud/disk fsync never stalls playback.
    func autosaveIfIdle() {
        guard isDirty, liveSnapshot == nil, !needsRestore, !autosaveInFlight, Date().timeIntervalSince(lastEdit) > 2 else { return }
        if let url = fileURL, Self.autosaves {
            // Copies dropped from Photos while it was unsaved go beside the project first.
            adoptHeldMedia(projectDir: url.deletingLastPathComponent())
            var saved = project
            let snapshot = project
            saved.stampRelativePaths(projectDir: url.deletingLastPathComponent())
            let removeRecovery = recoveryFor != nil
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let ok: Bool
                if let data = try? encoder.encode(SavedDocument(project: saved)) {
                    ok = (try? data.write(to: url, options: .atomic)) != nil
                    if ok && removeRecovery { try? FileManager.default.removeItem(at: recURL) }
                } else {
                    ok = false
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok else { return }
                        self.recoveryFor = nil
                        self.lastRecovered = nil
                        self.lastSession = url.path
                        if self.project == snapshot { self.isDirty = false }
                    }
                }
            }
        } else if let url = fileURL {
            guard lastRecovered != project else { return }
            let snapshot = project
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let ok: Bool
                if let data = try? JSONEncoder().encode(SavedDocument(project: snapshot)) {
                    ok = (try? data.write(to: recURL, options: .atomic)) != nil
                } else {
                    ok = false
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok else { return }
                        self.lastRecovered = snapshot
                        self.recoveryFor = url.path
                        self.lastSession = url.path
                    }
                }
            }
        } else if project.clips.isEmpty && project.assets.isEmpty {
            let recURL = recoveryURL
            autosaveQueue.async { try? FileManager.default.removeItem(at: recURL) }
            if lastSession == "untitled" { lastSession = nil }
        } else if lastRecovered != project {
            let snapshot = project
            let recURL = recoveryURL
            autosaveInFlight = true
            autosaveQueue.async { [weak self] in
                let ok: Bool
                if let data = try? JSONEncoder().encode(SavedDocument(project: snapshot)) {
                    ok = (try? data.write(to: recURL, options: .atomic)) != nil
                } else {
                    ok = false
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.autosaveInFlight = false
                        guard ok else { return }
                        self.lastRecovered = snapshot
                        self.recoveryFor = nil
                        self.lastSession = "untitled"
                    }
                }
            }
        }
    }

    func autosaveNow() {
        // Not reopened yet: what it keeps on disk is left as it is.
        guard !needsRestore else { return }
        commitLive()
        if let url = fileURL, Self.autosaves {
            guard isDirty else { return }
            write(to: url)
            lastSession = url.path
        } else if let url = fileURL {
            // Auto-save off: the file is left alone, and the changes wait in the recovery copy.
            guard isDirty, lastRecovered != project else { return }
            if let data = try? JSONEncoder().encode(SavedDocument(project: project)) {
                try? data.write(to: recoveryURL, options: .atomic)
                lastRecovered = project
                recoveryFor = url.path
                lastSession = url.path
            }
        } else if project.clips.isEmpty && project.assets.isEmpty {
            try? FileManager.default.removeItem(at: recoveryURL)
            if lastSession == "untitled" { lastSession = nil }
        } else if isDirty, lastRecovered != project {
            let encoder = JSONEncoder()
            if let data = try? encoder.encode(SavedDocument(project: project)) {
                try? data.write(to: recoveryURL, options: .atomic)
                lastRecovered = project
                recoveryFor = nil
                lastSession = "untitled"
            }
        }
    }

    /// Unsaved changes are let go: the recovery copy is removed, and the project counts as unchanged.
    func dropUnsaved() {
        try? FileManager.default.removeItem(at: recoveryURL)
        recoveryFor = nil
        lastRecovered = nil
        isDirty = false
        if fileURL == nil, lastSession == "untitled" { lastSession = nil }
    }

    /// Opens whatever was being worked on last time: the project file, or untitled work from the
    /// recovery copy. Nothing to reopen leaves the empty project that's already there.
    func restoreIfNeeded() {
        guard needsRestore else { return }
        needsRestore = false
        restoreLastSession()
    }

    private func restoreLastSession() {
        guard let last = lastSession else { return }
        if last == "untitled" {
            guard let data = try? Data(contentsOf: recoveryURL),
                  let doc = try? JSONDecoder().decode(SavedDocument.self, from: data) else { return }
            load(doc.project, url: nil, offerLocate: true)
            lastRecovered = doc.project
            isDirty = true
        } else if FileManager.default.fileExists(atPath: last) {
            let url = URL(fileURLWithPath: last)
            open(url: url)
            // Unsaved changes to it from last time (Auto-save off) come back, still unsaved.
            if recoveryFor == last, let data = try? Data(contentsOf: recoveryURL),
               var doc = try? JSONDecoder().decode(SavedDocument.self, from: data) {
                doc.project.resolveMovedMedia(projectDir: url.deletingLastPathComponent())
                load(doc.project, url: url, offerLocate: true)
                lastRecovered = doc.project
                isDirty = true
            }
        }
    }

    func open(url: URL) {
        do {
            var doc = try JSONDecoder().decode(SavedDocument.self, from: Data(contentsOf: url))
            doc.project.resolveMovedMedia(projectDir: url.deletingLastPathComponent())
            load(doc.project, url: url, offerLocate: true)
            noteRecent(url)
            // Test launches (`--open`, `--selftest`) don't change what opens next time.
            if !CommandLine.arguments.contains("--selftest"), !CommandLine.arguments.contains("--open") { lastSession = url.path }
        } catch {
            importError = "Couldn't open \(url.lastPathComponent)."
        }
    }

    var title: String {
        if needsRestore, let last = lastSession, last != "untitled" { return URL(fileURLWithPath: last).deletingPathExtension().lastPathComponent }
        return fileURL?.deletingPathExtension().lastPathComponent ?? "Untitled"
    }
    /// For its tab: unsaved changes, including ones waiting in a tab not reopened yet.
    var showsUnsaved: Bool {
        guard needsRestore, let last = lastSession else { return isDirty }
        return last == "untitled" || recoveryFor == last
    }
    /// The project file open in this tab (or to be, once it's reopened).
    var openPath: String? {
        if needsRestore, let last = lastSession, last != "untitled" { return last }
        return fileURL?.standardizedFileURL.path
    }
    /// Nothing in it: opening something can use this tab rather than a new one.
    var isBlank: Bool {
        !needsRestore && fileURL == nil && project.clips.isEmpty && project.assets.isEmpty && (project.folders ?? []).isEmpty
    }

    // MARK: Tabs in the background

    /// Sent behind another tab: playback stops and the player lets go of its frames and sound.
    func suspend() {
        guard !isBackground else { return }
        if isPlaying { pause() }
        commitLive()
        skim(to: nil)
        sourcePreview.clear()
        isBackground = true
        rebuildOnWake = true
        engine.unload()
        scrubber.shutDown()
    }

    /// Brought to the front again: the settings shared by all tabs are read again and the player is rebuilt.
    func resume() {
        let d = UserDefaults.standard
        if let v = d.object(forKey: "skimming") as? Bool, v != skimming { skimming = v }
        if let v = d.object(forKey: "thumbnails") as? Bool, v != thumbnails { thumbnails = v }
        if d.bool(forKey: "stickyEdges") != sticky { sticky = d.bool(forKey: "stickyEdges") }
        if d.bool(forKey: "loopPlayback") != loop { loop = d.bool(forKey: "loopPlayback") }
        if d.bool(forKey: "audioScrub") != audioScrub { audioScrub = d.bool(forKey: "audioScrub") }
        guard isBackground else { return }
        isBackground = false
        if audioScrub { scrubber.warmUp() }
        if AppDelegate.shared?.launching != true { restoreIfNeeded() }
        if rebuildOnWake { rebuildOnWake = false; setNeedsRebuild() }
        reloadChangedMedia()
        Task { await syncFolders() }
    }
    var canUndo: Bool { !undoStack.isEmpty || liveSnapshot != nil }
    var canRedo: Bool { !redoStack.isEmpty }
}
