import SwiftUI
import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

enum Tool { case move, cut }

enum DragPayload: Equatable {
    case asset(UUID)
    case solid
    case text
}

/// Zoom and scroll of the timeline. Kept separate so scrolling doesn't invalidate the whole UI.
@MainActor
final class TimelineViewState: ObservableObject {
    static let minPPS: CGFloat = 0.05
    static let maxPPS: CGFloat = 2400

    @Published var pps: CGFloat = 80
    @Published var scrollX: CGFloat = 0
    @Published var scrollY: CGFloat = 0
    @Published var rowHeight: CGFloat = 62
    @Published var viewWidth: CGFloat = 900
    @Published var viewHeight: CGFloat = 300
    /// Set until the timeline has reported its real size and the tracks have been centred in it.
    var needsInitialCentering = true
    /// Set when a non-empty project is opened so the timeline fits its entire duration once its real width is known.
    var needsInitialFit = false

    static let rowRange: ClosedRange<CGFloat> = 30...110
}

/// Publishes only when the visible frame number changes.
@MainActor
final class Clock: ObservableObject {
    @Published private(set) var frame = 0

    func update(time: Double, fps: Double) {
        let f = Int((time * fps).rounded())
        if f != frame { frame = f }
    }
}

struct SavedDocument: Codable {
    var version = 1
    var project: Project
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var project = Project() {
        didSet { lastEdit = Date() }
    }
    @Published var selection: Set<UUID> = [] {
        didSet {
            if !selection.isEmpty, !captionSelection.isEmpty || captionsFocused { captionSelection = []; captionsFocused = false }
            // Clips picked on the timeline (a click, ⌘A, a drop): Media lets go of its picks, so Delete is for the clips.
            if !selection.isEmpty, selection != oldValue, !mediaSelection.isEmpty || !folderSelection.isEmpty || !incomingSelection.isEmpty {
                clearMediaPicks()
            }
        }
    }

    /// Captions picked on the caption track (by `CaptionBlock.id`); picking clips clears them.
    @Published var captionSelection: Set<String> = []
    /// The caption track's header was clicked: the inspector shows the caption style.
    @Published var captionsFocused = false
    /// A caption to retype: the inspector puts its text field on it.
    @Published var captionEditRequest: String?
    /// Bumped as transcripts become ready, so captions waiting for one appear.
    var transcriptVersion = 0
    var captionCache: (key: Int, blocks: [CaptionBlock])?
    private var transcriptWatch: AnyCancellable?
    /// Items picked in the Media panel (click, ⇧-click for a range, ⌘-click to add or take away).
    /// Delete removes these while there are any; clicking the timeline clears them.
    @Published var mediaSelection: Set<UUID> = []
    /// Folders picked in the Media panel, by path, alongside items: Delete takes them out too.
    @Published var folderSelection: Set<String> = []
    var mediaAnchor: MediaPick?
    /// Files are being dragged over the window outside the Media panel and timeline: the panel shows they'll land in it.
    @Published var importDropHover = false
    /// Files another app is still writing for a drop (Photos): shown as placeholders at the end of Media.
    @Published var incomingFiles: [UUID] = []
    /// Placeholders picked in Media: Delete cancels them.
    @Published var incomingSelection: Set<UUID> = []
    /// For each drop, how many of its files were cancelled: those are thrown away as they arrive.
    var incomingCancels: [UUID: Int] = [:]
    /// The drop each placeholder belongs to.
    var incomingDrop: [UUID: UUID] = [:]
    /// Something the Media panel should scroll to (what was just imported).
    @Published var mediaReveal: MediaReveal?
    /// The folder open in the Media panel (its path); nil for the top.
    @Published var mediaFolder: String?
    /// Linked folders whose files are coming in, kept while they're still empty.
    var importingFolders = Set<UUID>()
    /// Files being imported right now, so the same file isn't brought in twice at once.
    var pendingImports = Set<String>()
    var syncingFolders = false
    /// Items taken out because their file was deleted from a linked folder: Undo doesn't bring them back.
    var droppedFromDisk = Set<UUID>()
    /// Files in linked folders that couldn't be imported, left alone from then on.
    var unreadable = Set<String>()
    @Published var tool: Tool = .move
    @Published var snapping = true
    /// Skimming: hovering over the timeline shows that frame in the viewer without moving the playhead.
    @Published var skimming = UserDefaults.standard.object(forKey: "skimming") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(skimming, forKey: "skimming")
            if !skimming { skim(to: nil) }
        }
    }
    /// Clip thumbnails: pictures in video and image clips. Off draws every clip as flat colour by
    /// media type, which reads more clearly on a busy or zoomed-out timeline.
    @Published var thumbnails = UserDefaults.standard.object(forKey: "thumbnails") as? Bool ?? true {
        didSet { UserDefaults.standard.set(thumbnails, forKey: "thumbnails") }
    }
    /// Where the viewer is skimmed to, if anywhere.
    var skimTime: Double?
    /// Audio scrubbing: hear short snippets while dragging the playhead or skimming. Off unless turned on.
    @Published var audioScrub = UserDefaults.standard.bool(forKey: "audioScrub") {
        didSet {
            UserDefaults.standard.set(audioScrub, forKey: "audioScrub")
            if audioScrub {
                scrubber.warmUp()
                scrubber.prepare(project: project, media: media)
            } else {
                scrubber.shutDown()
            }
        }
    }
    let scrubber = AudioScrubber()
    /// The last snippet heard, so the meters can show it.
    var lastScrubSound: (time: Double, at: Double)?

    /// Plays a snippet of the timeline's sound at a time, when audio scrubbing is on.
    func scrubSound(at t: Double) {
        guard audioScrub, !isPlaying else { return }
        scrubber.play(at: t)
        lastScrubSound = (t, CACurrentMediaTime())
    }
    /// Sticky edges: clips touching a clip that changes length move with it, closing or opening up
    /// the space instead of leaving a gap or overlapping.
    @Published var sticky = UserDefaults.standard.bool(forKey: "stickyEdges") {
        didSet { UserDefaults.standard.set(sticky, forKey: "stickyEdges") }
    }
    nonisolated(unsafe) private var gateActive = false
    @Published var isPlaying = false {
        didSet {
            guard isPlaying != oldValue else { return }
            gateActive = isPlaying
            if isPlaying { PlaybackGate.beginPlayback() } else { PlaybackGate.endPlayback() }
        }
    }
    @Published var fileURL: URL?
    @Published var isDirty = false
    @Published var showExport = false
    @Published var showAgents = false
    /// Playback starts over from the beginning when it reaches the end.
    @Published var loop = UserDefaults.standard.bool(forKey: "loopPlayback") {
        didSet { UserDefaults.standard.set(loop, forKey: "loopPlayback") }
    }
    /// Only the viewer is shown, full screen.
    @Published var viewerOnly = false
    @Published var importCount = 0
    @Published var importError: String?

    let view = TimelineViewState()
    let clock = Clock()
    let media = MediaStore()
    let meters = MeterState()
    let sourcePreview = SourcePreviewState()
    let engine = PlaybackEngine()
    let exports = ExportQueue()

    var playhead: Double = 0
    var tickHandlers: [() -> Void] = []
    /// Set while something is being dragged out of the library.
    var dragPayload: DragPayload?

    var undoStack: [Project] = []
    var redoStack: [Project] = []
    /// For each redo step, the library items there were before it: so redoing a deletion takes the
    /// items away again, without touching anything imported since.
    var redoKnown: [Set<UUID>] = []
    var liveSnapshot: Project?
    var liveTimer: Timer?
    var rebuildPending = false
    var lastRebuild = 0.0

    /// Which tab this is, for what it keeps between launches (its recovery copy, what it reopens).
    /// The first tab's is empty, so a project from before tabs reopens in it.
    let slot: String
    /// A tab that isn't in front: it doesn't play or rebuild, and holds no decoded frames.
    var isBackground: Bool
    /// What it had open last time is still to be reopened (a tab not looked at since launch waits until it is).
    var needsRestore: Bool
    var rebuildOnWake = false

    /// Set while the magic show is building a cut, so the player isn't rebuilt every frame.
    var rebuildSuspended = false {
        didSet { if !rebuildSuspended { setNeedsRebuild() } }
    }

    /// When the viewer last drew (its display link, every screen refresh while the window is on screen).
    var lastTick = 0.0
    /// Space was pressed while the viewer wasn't drawing (the window just opening, say): the clock starts with
    /// its next tick, so the picture and playhead start with it rather than jumping to catch up.
    var startOnTick = false

    /// The marker the timeline is showing its panel for.
    @Published var editingMarker: UUID?

    var settleWork: DispatchWorkItem?

    var lastRowsAbove: CGFloat = 0

    /// Set while a speed or zoom dot is dragged in the inspector: the playhead, which follows the dot, shows
    /// its time on the timeline as when it's dragged itself.
    @Published var showPlayheadTime = false

    /// A clip's properties copied (⌥⌘C): the clip itself, and its sound when it's a video with its own.
    @Published var copiedProperties: (picture: Clip?, sound: Clip?)?

    /// A section's values copied from a clip (its ⋯ menu), by the section's name: the whole clip is kept, and pasting
    /// takes from it only what that section shows.
    @Published var sectionCopies: [String: Clip] = [:]

    /// A grade copied from a clip, to paste onto others. What the clip hadn't got is taken off where it's pasted,
    /// so they match.
    @Published var copiedGrade: GradeCopy?

    /// Projects opened or saved recently, newest first, as macOS keeps them for this app.
    @Published var recentProjects: [URL] = NSDocumentController.shared.recentDocumentURLs

    var checkingDisk = false

    init(slot: String = "", background: Bool = false) {
        self.slot = slot
        isBackground = background
        let args = CommandLine.arguments
        needsRestore = !args.contains("--selftest") && !args.contains("--open")
        defer { sourcePreview.engine = engine }
        engine.onEnded = { [weak self] in
            guard let self else { return }
            if self.loop, self.project.duration > 0 {
                let start = self.loopSpan.start
                self.playhead = start
                self.engine.seek(to: start)
                self.engine.play()
                return
            }
            self.isPlaying = false
            self.playhead = self.project.duration
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                // Leaving macOS full screen while the viewer had it: back to the editor.
                if self?.viewerOnly == true, let window = note.object as? NSWindow {
                    self?.viewerOnly = false
                    ViewerScreen.exit(window)
                }
            }
        }
        // Back from another app: any media saved over there is opened again.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // A tab behind catches up when it's brought to the front.
                guard self?.isBackground == false else { return }
                self?.reloadChangedMedia()
                Task { await self?.syncFolders() }
            }
        }
        // A transcript ready: captions waiting for it appear.
        transcriptWatch = Transcripts.shared.$states.dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.project.captions != nil else { return }
                self.transcriptVersion += 1
                self.objectWillChange.send()
                self.setNeedsRebuild()
            }
        }
        media.onStillLoaded = { [weak self] in self?.setNeedsRebuild() }
        media.onReverseReady = { [weak self] in self?.setNeedsRebuild() }
        media.onEnhanceReady = { [weak self] in self?.setNeedsRebuild() }
        Task {
            await BaseVideo.load()
            self.setNeedsRebuild()
            // `--open <project.room>` loads a project at launch.
            let args = CommandLine.arguments
            if let i = args.firstIndex(of: "--open"), args.count > i + 1 {
                self.open(url: URL(fileURLWithPath: args[i + 1]))
                if let j = args.firstIndex(of: "--seek"), args.count > j + 1, let t = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.seek(to: t)
                }
                // `--pps N` (testing): the timeline zoomed to N points a second.
                if let j = args.firstIndex(of: "--pps"), args.count > j + 1, let v = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.setView(pps: CGFloat(v), scrollX: 0)
                }
                if let j = args.firstIndex(of: "--rows"), args.count > j + 1, let r = Double(args[j + 1]) {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    self.setView(rowHeight: CGFloat(r))
                    self.centerRows()
                }
                if args.contains("--select-first"), let first = self.project.clips.first {
                    self.selection = self.project.linked([first.id])
                }
                if args.contains("--reverse-first") { self.reverseSelection() }
                if args.contains("--edit-marker"), let m = self.project.markerList.dropFirst().first {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    self.editingMarker = m.id
                }
                // `--scrub-test` (testing): drags the playhead back and forth like a fast scrub, 60 moves a
                // second, and times how far the shown frame falls behind.
                // `--scrub-test [exact]` (testing): drags the playhead like a hand scrub (back and forth across
                // a few seconds, 60 moves a second) and counts how often the viewer's picture changes.
                // `--loop-test` (testing): plays the last two seconds on Loop, three times round, and reports
                // the longest wait between new frames in the viewer at each wrap (a frame is ~17-42 ms).
                if args.contains("--loop-test") {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    let d = self.project.duration
                    self.loop = true
                    // `--loop-test inout`: an in/out range in the middle instead of the whole timeline.
                    if args.contains("inout") { self.mutate { $0.inPoint = d * 0.3; $0.outPoint = d * 0.3 + 1.5 } }
                    self.seek(to: args.contains("inout") ? d * 0.3 + 1 : max(0, d - 2))
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    self.play()
                    var lastShown = -1.0, lastChange = CACurrentMediaTime(), prevPlayhead = self.playhead
                    var gaps: [(at: Double, gap: Double)] = [], wrapTimes: [Double] = []
                    let t0 = CACurrentMediaTime()
                    while CACurrentMediaTime() - t0 < 7.2 {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                        let now = CACurrentMediaTime()
                        if self.engine.shownTime != lastShown {
                            if lastShown >= 0 { gaps.append((now, now - lastChange)) }
                            lastShown = self.engine.shownTime
                            lastChange = now
                        }
                        if self.playhead < prevPlayhead - 0.5 {
                            wrapTimes.append(now)
                            // What the viewer shows next, and where the playhead is, right after wrapping.
                            var firstShown = self.engine.shownTime
                            let ph = self.playhead
                            for _ in 0..<50 where firstShown > ph + 0.5 { try? await Task.sleep(nanoseconds: 1_000_000); firstShown = self.engine.shownTime }
                            FileHandle.standardError.write(String(format: "LOOP wrap: playhead %.4f, first frame shown %.4f (loop start %.4f)\n", ph, firstShown, self.loopSpan.start).data(using: .utf8)!)
                        }
                        prevPlayhead = self.playhead
                    }
                    let typical = gaps.map(\.gap).sorted()[gaps.count / 2]
                    let wraps = wrapTimes.map { w in
                        String(format: "%.0f ms", (gaps.filter { abs($0.at - w) < 0.5 }.map(\.gap).max() ?? 0) * 1000)
                    }
                    FileHandle.standardError.write(String(format: "LOOP typical frame %.0f ms\n", typical * 1000).data(using: .utf8)!)
                    self.pause()
                    FileHandle.standardError.write("LOOP wraps=\(wraps.count) longest gap at each: \(wraps.joined(separator: ", "))\n".data(using: .utf8)!)
                    exit(0)
                }
                if args.contains("--scrub-test") {
                    try? await Task.sleep(nanoseconds: 4_000_000_000)
                    // The made-ahead frames for what's on the timeline, unless testing without them.
                    let made = Date()
                    let videos = Set(self.project.clips.filter { $0.kind == .video }.compactMap(\.assetID))
                    while !args.contains("exact"), !videos.allSatisfy({ self.media.scrubCache.has($0) }), Date().timeIntervalSince(made) < 120 {
                        try? await Task.sleep(nanoseconds: 100_000_000)
                    }
                    FileHandle.standardError.write(String(format: "SCRUB frames ready after %.1fs\n", Date().timeIntervalSince(made)).data(using: .utf8)!)
                    let d = self.project.duration
                    let exact = args.contains("exact")
                    var last = -1.0, updates = 0
                    let t0 = Date()
                    for i in 0..<240 {
                        let u = Double(i) / 60
                        let t = min(d - 0.1, d * 0.2 + min(2.5, d * 0.35) * (1 - cos(u * 2.2)))
                        if exact { self.seek(to: t) } else { self.scrub(to: t) }
                        try? await Task.sleep(nanoseconds: 16_000_000)
                        if self.engine.shownTime != last { updates += 1; last = self.engine.shownTime }
                    }
                    let secs = Date().timeIntervalSince(t0)
                    let stop = Date()
                    while abs(self.engine.shownTime - self.playhead) > 1.5 / self.project.fps, Date().timeIntervalSince(stop) < 3 {
                        try? await Task.sleep(nanoseconds: 2_000_000)
                    }
                    FileHandle.standardError.write(String(format: "SCRUB %@: viewer updated %.0f times a second, exact frame %.0f ms after stopping (shown %.3f, playhead %.3f)\n",
                                                          exact ? "exact" : "fast", Double(updates) / secs, Date().timeIntervalSince(stop) * 1000,
                                                          self.engine.shownTime, self.playhead).data(using: .utf8)!)
                    // The same moment, exact and from scrub frames: how far apart their colours are (0-255).
                    if !exact, let still = self.engine.lastFrame {
                        func mean(_ b: CVPixelBuffer) -> [Double] {
                            CVPixelBufferLockBaseAddress(b, .readOnly)
                            defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }
                            let w = CVPixelBufferGetWidth(b), h = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b)
                            guard let base = CVPixelBufferGetBaseAddress(b)?.assumingMemoryBound(to: UInt8.self) else { return [] }
                            var sum = [0.0, 0.0, 0.0], n = 0.0
                            for y in stride(from: 0, to: h, by: 8) { for x in stride(from: 0, to: w, by: 8) {
                                let p = base + y * row + x * 4
                                sum[0] += Double(p[2]); sum[1] += Double(p[1]); sum[2] += Double(p[0]); n += 1 } }
                            return sum.map { $0 / n }
                        }
                        let a = mean(still)
                        _ = self.engine.showScrubFrame(at: self.playhead, cache: self.media.scrubCache)
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        if let scrubbed = self.engine.lastFrame, scrubbed !== still {
                            let b = mean(scrubbed)
                            FileHandle.standardError.write(String(format: "SCRUB colour exact RGB %.1f %.1f %.1f, scrub frame %.1f %.1f %.1f\n",
                                                                  a[0], a[1], a[2], b[0], b[1], b[2]).data(using: .utf8)!)
                        }
                        self.engine.endScrubFrames()
                    }
                    // One seek at a time, each to somewhere new: how long until its frame is on screen.
                    var waits: [Double] = []
                    for i in 0..<24 {
                        let t = d * (0.1 + 0.8 * Double((i * 7) % 24) / 24)
                        let asked = Date()
                        if exact { self.seek(to: t) } else { self.scrub(to: t) }
                        while abs(self.engine.shownTime - self.playhead) > (exact ? 1.5 / self.project.fps : 0.8), Date().timeIntervalSince(asked) < 2 {
                            try? await Task.sleep(nanoseconds: 1_000_000)
                        }
                        waits.append(Date().timeIntervalSince(asked) * 1000)
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                    waits.sort()
                    FileHandle.standardError.write(String(format: "SEEK %@: median %.0f ms, slowest %.0f ms (shown vs asked: %.3f / %.3f)\n", exact ? "exact" : "fast",
                                                          waits[waits.count / 2], waits.last!, self.engine.shownTime, self.playhead).data(using: .utf8)!)
                }
                if args.contains("--show-export") { self.showExport = true }
                if args.contains("--show-agents") { self.showAgents = true }
                // `--import-test <file>` (testing): imports it and times its Media poster and a timeline frame.
                // `--import-offer`: offering to match the sequence to it, as a drop does.
                if let k = args.firstIndex(of: "--import-test"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let t0 = Date()
                    self.importFiles([url], offerMatch: args.contains("--import-offer")) { assets in
                        guard let a = assets.first else { return }
                        FileHandle.standardError.write(String(format: "IMPORT imported %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                        if args.contains("--to-timeline") {
                            let payload = DragPayload.asset(a.id)
                            self.insert(self.makeClips(payload, at: 0, videoTrack: self.project.videoTracks[0].id, audioTrack: self.project.audioTracks[0].id))
                        }
                        Task { @MainActor in
                            var poster = false, frame = false
                            while Date().timeIntervalSince(t0) < 120, !(poster && frame) {
                                if !poster, self.media.posters[a.id] != nil {
                                    poster = true
                                    FileHandle.standardError.write(String(format: "IMPORT poster %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                                }
                                if !frame, self.media.thumbnail(asset: a.id, time: a.duration / 2) != nil {
                                    frame = true
                                    FileHandle.standardError.write(String(format: "IMPORT frame %.2fs\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
                                }
                                try? await Task.sleep(nanoseconds: 50_000_000)
                            }
                            if !poster { FileHandle.standardError.write("IMPORT poster never\n".data(using: .utf8)!) }
                        }
                    }
                }
                // `--switch-theme light` (testing): change the theme while running, as Settings does.
                if let k = args.firstIndex(of: "--switch-theme"), args.count > k + 1, let theme = AppTheme(rawValue: args[k + 1]) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    ThemeStore.shared.theme = theme
                }
                // `--scrub-test` (testing): how long a hover-scrub frame takes once the strips are made.
                if args.contains("--scrub-test") {
                    try? await Task.sleep(nanoseconds: 12_000_000_000)
                    for a in self.project.assets where a.kind == .video {
                        var hits = 0
                        let t0 = CACurrentMediaTime()
                        for i in 0...100 where self.media.instantFrame(asset: a, at: Double(i) / 100) != nil { hits += 1 }
                        let ms = (CACurrentMediaTime() - t0) * 1000 / 101
                        FileHandle.standardError.write("SCRUB \(a.name) \(hits)/101 frames ready, \(String(format: "%.2f", ms)) ms each\n".data(using: .utf8)!)
                    }
                }
                // `--media-menu header|empty` (testing): right-click the Media panel's header or the space under its list.
                if let k = args.firstIndex(of: "--media-menu"), args.count > k + 1,
                   let r = MagicAnchors.rect("libraryList"), let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let at = args[k + 1] == "header" ? NSPoint(x: r.minX + 60, y: r.maxY + 22) : NSPoint(x: r.midX, y: r.minY + 30)
                    if let e = NSEvent.mouseEvent(with: .rightMouseDown, location: at, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                        DispatchQueue.main.async { w.sendEvent(e) }
                    }
                }
                // `--toggle-time` (testing): switch Show time as a few times, as clicking it would.
                if args.contains("--toggle-time") {
                    for _ in 0..<4 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        let before = self.playhead
                        ThemeStore.shared.timeStyle = ThemeStore.shared.timeStyle == .simple ? .timecode : .simple
                        var seen: [Double] = []
                        for _ in 0..<6 { try? await Task.sleep(nanoseconds: 50_000_000); seen.append(self.playhead) }
                        FileHandle.standardError.write("TOGGLE TIME \(ThemeStore.shared.timeStyle) playhead \(before) -> \(seen)\n".data(using: .utf8)!)
                    }
                }
                // `--scenes <file>` (testing): what Vision sees in a video, every label it gives at 0.2 or more.
                if let k = args.firstIndex(of: "--scenes"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let d = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 5
                    let tags = await SceneTagStore.seeVideo(url, duration: d)
                    let all = await SceneTagStore.allLabels(url, duration: d)
                    FileHandle.standardError.write("SCENES kept: \(tags?.tags.map { "\($0.name) \($0.confidence)" }.joined(separator: ", ") ?? "-")\nSCENES all: \(all)\n".data(using: .utf8)!)
                }
                // `--transcribe <file>` (testing): hear a file and log its words with their times.
                if let k = args.firstIndex(of: "--transcribe"), args.count > k + 1 {
                    let url = URL(fileURLWithPath: args[k + 1])
                    let t0 = Date()
                    let heard = await Transcripts.transcribe(url)
                    let t: Transcript? = { if case .heard(let x) = heard { return x } else { return nil } }()
                    let words = t?.words.map { String(format: "%.2f-%.2f %@", $0.start, $0.end, $0.text) }.joined(separator: " | ") ?? "nil"
                    FileHandle.standardError.write("TRANSCRIBE \(String(format: "%.1f", Date().timeIntervalSince(t0)))s [\(t?.language ?? "-")] \(words)\n".data(using: .utf8)!)
                }
                if args.contains("--play") { self.play() }
                // `--captions-test <file> <out.png>` (testing): captions a clip of someone talking, logs the
                // captions once what's said has been heard, and draws one over grey to the PNG.
                if let k = args.firstIndex(of: "--captions-test"), args.count > k + 2 {
                    self.importFiles([URL(fileURLWithPath: args[k + 1])], offerMatch: false) { assets in
                        guard let a = assets.first else { return }
                        let v = self.project.videoTracks[0].id, au = self.project.audioTracks[0].id
                        self.insert(self.makeClips(.asset(a.id), at: 0, videoTrack: v, audioTrack: au))
                        let n = self.addCaptions(to: [])
                        Task { @MainActor in
                            let t0 = CACurrentMediaTime()
                            while self.captionBlocks.isEmpty, CACurrentMediaTime() - t0 < 120 {
                                try? await Task.sleep(nanoseconds: 250_000_000)
                            }
                            let blocks = self.captionBlocks
                            var log = "CAPTIONS clips=\(n) blocks=\(blocks.count) after \(Int(CACurrentMediaTime() - t0))s\n"
                            for b in blocks { log += String(format: "  %.2f-%.2f  ", b.start, b.end) + b.text + "\n" }
                            if let b = blocks.dropFirst().first ?? blocks.first, let track = self.project.captions {
                                let size = CGSize(width: 1920, height: 1080)
                                let layers = CaptionRenderer.layers([b], style: track.style)
                                let t = b.words.count > 1 ? (b.words[1].start + b.words[1].end) / 2 : (b.start + b.end) / 2
                                let grey = CIImage(color: CIColor(red: 0.45, green: 0.5, blue: 0.55)).cropped(to: CGRect(origin: .zero, size: size))
                                let image = layers.first { t >= $0.start && t < $0.end }?.image(output: size).map { $0.composited(over: grey) } ?? grey
                                if let cg = TimelineCompositor.context.createCGImage(image, from: CGRect(origin: .zero, size: size)) {
                                    let rep = NSBitmapImageRep(cgImage: cg)
                                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[k + 2]))
                                }
                            }
                            // The AI's fix: the second caption retyped, the third taken out.
                            if blocks.count >= 3 {
                                let out = try? await MCPTools.call("set_captions", ["edit": [["at": (blocks[1].start + blocks[1].end) / 2, "text": "We made Editroom"],
                                                                                            ["at": blocks[2].start + 0.01, "text": ""]]], model: self, client: nil)
                                let now = self.captionBlocks
                                log += "CAPTIONS edit via set_captions: \(out == nil ? "failed" : "ok")\n"
                                for b in now.prefix(4) { log += String(format: "  %.2f-%.2f  ", b.start, b.end) + b.text + "\n" }
                            }
                            FileHandle.standardError.write(log.data(using: .utf8)!)
                        }
                    }
                }
                // `--handoff-test <file>` (testing): plays two copies of a clip, moves the second while playing,
                // and logs how evenly the playhead kept moving (the longest it stood still).
                if let k = args.firstIndex(of: "--handoff-test"), args.count > k + 1 {
                    self.importFiles([URL(fileURLWithPath: args[k + 1])], offerMatch: false) { assets in
                        guard let a = assets.first else { return }
                        let v = self.project.videoTracks[0].id, au = self.project.audioTracks[0].id
                        let len = min(a.duration, 4)
                        var clips = self.makeClips(.asset(a.id), at: 0, videoTrack: v, audioTrack: au)
                        clips += self.makeClips(.asset(a.id), at: a.duration, videoTrack: v, audioTrack: au)
                        self.insert(clips)
                        // `--handoff-hdr`: in an HDR project.
                        if args.contains("--handoff-hdr") { self.project.hdr = true }
                        Task { @MainActor in
                            // `--handoff-captions`: with the clips captioned (heard first).
                            if args.contains("--handoff-captions") {
                                self.addCaptions(to: [])
                                if let url = self.media.soundURL(a.id) { _ = await Transcripts.shared.ready(url) }
                                FileHandle.standardError.write("CAPTIONS \(self.captionBlocks.count)\n".data(using: .utf8)!)
                            }
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            if args.contains("--handoff-loop") {
                                self.project.inPoint = 0.5
                                self.project.outPoint = 2.0
                                self.loop = true
                            }
                            self.play()
                            var samples: [(wall: Double, head: Double)] = []
                            let t0 = CACurrentMediaTime()
                            var moved = false, moves = 0
                            var lastShown = -1.0, lastChange = CACurrentMediaTime(), frameGap = 0.0, backward = 0
                            while CACurrentMediaTime() - t0 < 3.5 {
                                if args.contains("--handoff-mute"), !moved, CACurrentMediaTime() - t0 > 1 {
                                    // `--handoff-mute`: mutes and unmutes the first audio track instead.
                                    moved = true
                                    FileHandle.standardError.write("MUTE on\n".data(using: .utf8)!)
                                    self.mutate { $0.audioTracks[0].muted = true }
                                    Task { @MainActor in
                                        try? await Task.sleep(nanoseconds: 700_000_000)
                                        FileHandle.standardError.write("MUTE off\n".data(using: .utf8)!)
                                        self.mutate { $0.audioTracks[0].muted = false }
                                    }
                                }
                                if moves < (args.contains("--handoff-none") ? 0 : 3), CACurrentMediaTime() - t0 > 1 + Double(moves) * 0.8 {
                                    moves += 1
                                    moved = true
                                    let second = self.project.clips.filter { $0.start > 0.5 }.map(\.id)
                                    if args.contains("--handoff-track") {
                                        // `--handoff-track`: the second copy goes up a track instead (V1→V2, A1→A2).
                                        self.mutate { p in
                                            let v2 = p.videoTracks[1].id, a2 = p.audioTracks[1].id
                                            for id in second { if let i = p.index(of: id) { p.clips[i].trackID = p.clips[i].kind == .audio ? a2 : v2 } }
                                        }
                                    } else {
                                        self.mutate { p in for id in second { if let i = p.index(of: id) { p.clips[i].start += 0.5 } } }
                                    }
                                }
                                if CACurrentMediaTime() - t0 > 0.5 { samples.append((CACurrentMediaTime(), self.playhead)) }
                                if CACurrentMediaTime() - t0 > 0.5, self.engine.shownTime != lastShown {
                                    let now = CACurrentMediaTime()
                                    if lastShown >= 0 { frameGap = max(frameGap, now - lastChange); if self.engine.shownTime < lastShown { backward += 1 } }
                                    lastShown = self.engine.shownTime
                                    lastChange = now
                                }
                                try? await Task.sleep(nanoseconds: 2_000_000)
                            }
                            var stall = 0.0, since = samples[0].wall
                            for i in 1..<samples.count {
                                if samples[i].head > samples[i - 1].head + 1e-6 { since = samples[i].wall } else { stall = max(stall, samples[i].wall - since) }
                            }
                            let drift = (samples.last!.head - samples[0].head) - (samples.last!.wall - samples[0].wall)
                            FileHandle.standardError.write(String(format: "HANDOFF longest still %.0f ms, drift %.0f ms, playing=%@ len=%.1f, moves %d, longest between viewer frames %.0f ms, backward %d\n",
                                                                  stall * 1000, drift * 1000, self.isPlaying ? "yes" : "no", len, moves, frameGap * 1000, backward).data(using: .utf8)!)
                        }
                    }
                }
                if args.contains("--magic") {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    LocalMagic.run("", model: self)
                }
                if args.contains("--magic-ask") {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    // `--magic-tab claude|chatgpt|local` picks the tab first.
                    if let k = args.firstIndex(of: "--magic-tab"), args.count > k + 1, let tab = MagicAgent.Tab(rawValue: args[k + 1]) {
                        MagicAgent.shared.tab = tab
                    }
                    MagicAgent.shared.asking = true
                    // `--magic-reopen` (testing): close the popover and open it again, as after looking around.
                    if args.contains("--magic-reopen") {
                        try? await Task.sleep(nanoseconds: 2_500_000_000)
                        MagicAgent.shared.asking = false
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                        FileHandle.standardError.write("MAGIC REOPEN kept \"\(MagicAgent.shared.prompt)\"\n".data(using: .utf8)!)
                        MagicAgent.shared.asking = true
                    }
                }
                // `--magic-note` (testing): shows a sample finished note.
                if args.contains("--magic-note") {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    MagicAgent.shared.note = MagicAgent.Note(agent: .chatgpt, text: "I cut it from 12 seconds to 8, took out the repeated shots, and timed the cuts to the music. Your library has no sound effects, so I couldn't add any.", changed: true, detail: "GPT-6.2-Sol · Low · 56s")
                }
                // `--magic-local "request"` (testing): Local Magic with a request, read on this Mac.
                if let k = args.firstIndex(of: "--magic-local"), args.count > k + 1 {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    LocalMagic.run(args[k + 1], model: self)
                }
                // `--magic-ai claude|chatgpt "request"` (testing): Magic with an AI, logged to stderr.
                if let k = args.firstIndex(of: "--magic-ai"), args.count > k + 1,
                   let kind = MagicAgent.Kind(rawValue: args[k + 1]) {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    let request = args.count > k + 2 && !args[k + 2].hasPrefix("--") ? args[k + 2] : ""
                    MagicAgent.shared.start(request: request, with: kind, model: self)
                }
                if args.contains("--curve-menu") {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    let (menu, current) = CurveMenu.menu(selection: .easeIn, rising: true) { _ in }
                    menu.popUp(positioning: current, at: NSPoint(x: 400, y: 600), in: nil)
                }
                // `--queue-exports <dir>`: queues a 4K HEVC and a WAV export, for checking the queue.
                if let k = args.firstIndex(of: "--queue-exports"), args.count > k + 1 {
                    let dir = URL(fileURLWithPath: args[k + 1])
                    var video = ExportSettings()
                    video.height = 2160
                    video.codec = .hevc
                    var audio = ExportSettings()
                    audio.format = .wav
                    self.exports.add(project: self.project, media: self.media, settings: video, url: dir.appendingPathComponent("queued_4k.mp4"))
                    self.exports.add(project: self.project, media: self.media, settings: audio, url: dir.appendingPathComponent("queued.wav"))
                }
                if args.contains("--viewer-fullscreen") {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    self.toggleViewerFullScreen()
                }
            } else if !args.contains("--selftest") {
                // Files that opened the app have arrived by the time launching ends.
                for _ in 0..<100 where AppDelegate.shared?.launching == true { try? await Task.sleep(nanoseconds: 20_000_000) }
                if !self.isBackground { self.restoreIfNeeded() }
            }
        }
        if audioScrub, !background { scrubber.warmUp() }
        if !CommandLine.arguments.contains("--selftest") {
            autosaveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.autosaveIfIdle() }
            }
        }
    }

    // MARK: Autosave and recovery

    var autosaveTimer: Timer?
    var lastEdit = Date.distantPast
    var lastRecovered: Project?
    let autosaveQueue = DispatchQueue(label: "editroom.autosave", qos: .utility)
    var autosaveInFlight = false

    deinit {
        if gateActive { PlaybackGate.endPlayback() }
    }
}
