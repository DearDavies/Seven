import AppKit
import AVFoundation
import Combine
import ImageIO
import UniformTypeIdentifiers

/// Owns the committed catalog and orders all publication, removal, and eviction on the main actor.
/// Screenshots, recordings and clipboard contents share one folder, one timeline and one count. Recordings and copied
/// files are kept by where they are, so nothing large is held twice. The count and expiry leave out what the user put in
/// a group.
@MainActor
final class ScreenshotShelfStore: ObservableObject {
    enum Kind: Equatable, Sendable {
        case screenshot
        case recording(ScreenRecordingExportFormat, seconds: Double)
        /// An image, text or web address copied in another app.
        case picture, text, link
        /// Files copied in Finder, kept by where they are.
        case file(FileLook)

        var isFile: Bool { if case .file = self { true } else { false } }
    }

    /// How a copied file shows: a video or picture as itself, a folder, or any other file.
    enum FileLook: Equatable, Sendable {
        case document, folder, image, video

        var isMedia: Bool { self == .image || self == .video }
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let id: UUID
        let date: Date
        /// Points for a screenshot; pixels for a recording.
        let size: CGSize
        /// The file the user saved this entry to, if any; it may since have been moved or deleted.
        var savedFile: URL?
        /// The shelf's own copy: one file per entry, named so it sorts by time.
        let file: URL
        var kind: Kind = .screenshot
        var bytes: Int64 = 0

        /// The start of a text, or a whole web address.
        var excerpt: String?
        /// A link's page name.
        var title: String?
        /// The app a clipboard entry was copied in.
        var source: String?
        /// The same app's bundle identifier, for its icon; absent in entries made before icons were shown.
        var sourceBundle: String?
        var digest: String?
        var group: UUID?
        /// Where copied files are, or a recording kept by reference; the shelf holds no copy of them.
        var files: [URL] = []

        var isRecording: Bool { if case .recording = kind { true } else { false } }
        /// The file holding the picture, text or video: a recording's own file, or the shelf's for one collected before
        /// recordings were kept by reference.
        var media: URL { isRecording ? files.first ?? file : file }
        /// A recording that was only copied, kept by its delivery file, which outlives the copy by a day.
        var isCopiedRecording: Bool { isRecording && !files.isEmpty && savedFile == nil }
        var isText: Bool { kind == .text || kind == .link }
        /// Can be edited, pinned and recognized.
        var isImage: Bool { kind == .screenshot || kind == .picture }
        var isFromClipboard: Bool { isText || kind == .picture || fileLook != nil }
        var fileLook: FileLook? { if case .file(let look) = kind { look } else { nil } }
        /// Pictures and moving pictures, whatever brought them.
        var isMedia: Bool { !isText && fileLook?.isMedia != false }
        /// Files that are neither a picture nor a video.
        var isFile: Bool { fileLook.map { !$0.isMedia } ?? false }
        /// Shown on film: recordings, and a copied video or GIF.
        var isFilm: Bool {
            switch kind {
            case .recording, .file(.video): true
            case .file(.image): files.first?.pathExtension.lowercased() == "gif"
            default: false
            }
        }
    }

    /// A delivered recording, read from a file that outlives the window that produced it.
    struct Recording: Sendable {
        let file: URL
        let format: ScreenRecordingExportFormat
        let seconds: Double
        let pixelSize: CGSize
    }

    struct Limits: Sendable {
        /// Counts offered in settings; the default keeps 100. Settings show every rule that removes entries.
        static let countOptions = [50, 100, 200, 500]
        static let defaultCount = 100
        var count = defaultCount
        var entryBytes = 256 * 1_024 * 1_024
        /// Matches the long screenshot cap, so every long screenshot fits.
        var pixels = ScreenshotScrollPolicy.maximumPixels
        var pending = 2
        /// Below this much free space on the volume new screenshots are skipped; existing ones are kept.
        var minimumFreeBytes: Int64 = 5 * 1_024 * 1_024 * 1_024

        func accepts(width: Int, height: Int) -> Bool {
            width > 0 && height > 0 && width <= pixels / height
        }
    }

    struct Image: Sendable {
        let raster: CGImage
        let size: CGSize
    }

    /// Kept in an extended attribute on the entry's own file, so each entry stays a single file.
    private struct Record: Codable, Equatable {
        let date: Date
        let size: CGSize
        /// Absent in records written before saves were remembered.
        var savedPath: String?
        /// Present only for recordings.
        var format: String?
        var seconds: Double?
        /// "text", "link", "image" or "files" for clipboard contents; "recording" for a recording kept by reference.
        var content: String?
        var title: String?
        var source: String?
        var sourceBundle: String?
        var digest: String?
        /// The group the user put the entry in.
        var group: UUID?
        /// Present only for files: "document", "folder", "image", "video" or "several"; a video's length is in `seconds`.
        var look: String?
    }

    /// In bytes, so that a record always fits its size limit.
    private static let titleBytes = 360
    private static let sourceBytes = 120
    /// Bundle identifiers are at most 255 characters.
    private static let bundleBytes = 255
    /// The list of paths a files entry holds; a thousand long paths fit.
    nonisolated private static let fileListBytes = 1_024 * 1_024
    /// Read back for a card; a web address is kept whole up to here too.
    nonisolated private static let excerptBytes = 4_096
    private static let groupsFile = "Groups.json"
    /// Written once the preset lists were added, so that those the user deletes stay deleted. Holds the version of the
    /// presets added; a later version may add more.
    private static let presetsFile = "Presets"
    private static let presetsVersion = "1"
    /// `Groups.json` is there but could not be read: left as it is until the user changes the lists themselves.
    private var groupsAreUnreadable = false

    /// Room for the date, size and one saved path of up to `PATH_MAX` bytes.
    nonisolated private static let recordByteLimit = 2_048
    nonisolated private static let recordAttribute = "com.crissun.seven.shelf"

    private enum Removal { case removed, staged, failed }

    /// An entry the user deleted, whose file waits under a hidden name in case the deletion is undone.
    private struct Removed {
        let entry: Entry
        let held: URL
    }

    private enum Source {
        case screenshot(NSImage)
        case raster(Image)
        case backing(ScreenshotClipboardBacking)
        case recording(Recording)
        /// Text, which is written without waiting in line.
        case clip
    }

    private struct Write {
        let id: UUID
        let date: Date
        let source: Source
        let savedFile: URL?
        var clip: ScreenshotShelfClip?
    }

    nonisolated static func directory(home: URL = FileManager.default.homeDirectoryForCurrentUser, variant: String?) -> URL {
        AppDataPaths.directory(homeDirectory: home, variant: variant).appending(path: "Shelf", directoryHint: .isDirectory)
    }

    /// Where builds before the single-file layout kept one folder per screenshot.
    nonisolated static func legacyDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser, variant: String?) -> URL {
        AppDataPaths.directory(homeDirectory: home, variant: variant).appending(path: "Screenshots", directoryHint: .isDirectory)
    }

    /// Thumbnails are a cache: the system may purge them and the shelf draws them again from each entry's file.
    nonisolated static func thumbnailDirectory(home: URL = FileManager.default.homeDirectoryForCurrentUser, variant: String?) -> URL {
        AppDataPaths.cacheDirectory(homeDirectory: home, variant: variant).appending(path: "ShelfThumbnails", directoryHint: .isDirectory)
    }

    /// `limits` must already hold the saved choices: loading trims to them, so a default would remove what a larger choice keeps.
    static func production(limits: Limits, bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> ScreenshotShelfStore {
        let variant = AppDataPaths.variant(bundleIdentifier: bundleIdentifier)
        return ScreenshotShelfStore(directory: directory(variant: variant), thumbnails: thumbnailDirectory(variant: variant),
                                    legacyDirectory: legacyDirectory(variant: variant), limits: limits, addsPresets: true)
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var limits: Limits
    @Published private(set) var groups: [ScreenshotShelfGroup] = []
    private let directory: URL
    private let thumbnails: URL
    private let legacyDirectory: URL?
    private let prepare: @Sendable (Image, URL, Int) async throws -> Int
    private let freeBytes: (URL) -> Int64?
    private var pending: [Write] = []
    private var writer: Task<Void, Never>?
    private var revision = UUID()
    private var acceptingWrites = true
    private var draining = false
    /// Deletions that can be undone, latest last; each holds the entries that went together. Lives until the app quits.
    private var removals: [[Removed]] = []
    private var lifetime: TimeInterval?
    private var expiryTimer: Timer?
    private static let expiryInterval: TimeInterval = 60 * 60

    /// `thumbnails` defaults to a hidden folder beside the catalog, which suits stores outside the app's own data.
    init(
        directory: URL,
        thumbnails: URL? = nil,
        legacyDirectory: URL? = nil,
        limits: Limits = Limits(),
        prepare: (@Sendable (Image, URL, Int) async throws -> Int)? = nil,
        freeBytes: @escaping (URL) -> Int64? = ScreenshotShelfStore.freeBytes(near:),
        addsPresets: Bool = false
    ) {
        self.directory = directory
        self.thumbnails = thumbnails ?? directory.appending(path: ".thumbnails", directoryHint: .isDirectory)
        self.legacyDirectory = legacyDirectory
        self.limits = limits
        self.prepare = prepare ?? { try await Self.prepare($0, stage: $1, limit: $2) }
        self.freeBytes = freeBytes
        removeLegacyDirectory()
        load()
        if addsPresets { addPresetsOnce() }
        startExpiryTimer()
    }

    private static func isLimited(_ entry: Entry) -> Bool { entry.group == nil }

    /// What the count applies to, so entries in a group are left out.
    var keptCount: Int { entries.count(where: Self.isLimited) }

    /// Entries a count limit would remove, oldest first.
    func entriesBeyond(countLimit count: Int) -> Int { max(0, keptCount - count) }

    /// Applies a new retention count, removing the oldest entries beyond it.
    func setCountLimit(_ count: Int) {
        limits.count = count
        trim()
    }

    /// Entries a lifetime would remove now.
    func entriesBeyond(lifetime: TimeInterval, at now: Date = Date()) -> Int {
        entries.count { $0.group == nil && now.timeIntervalSince($0.date) >= lifetime }
    }

    /// How long entries stay after they were added; nil keeps them. Checked at once and then every hour.
    func setLifetime(_ lifetime: TimeInterval?) {
        self.lifetime = lifetime
        removeExpired()
    }

    /// Runs for the store's life: copied recordings leave with their delivery file whether or not a lifetime is set.
    private func startExpiryTimer() {
        removeExpired()
        let timer = Timer(timeInterval: Self.expiryInterval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.removeExpired()
            }
        }
        timer.tolerance = Self.expiryInterval / 10
        RunLoop.main.add(timer, forMode: .common)
        expiryTimer = timer
    }

    /// Deletes entries past their lifetime for good, deleted ones that could still be undone included, and copied
    /// recordings whose delivery file is due to go or gone, which nothing else could bring back.
    func removeExpired(at now: Date = Date()) {
        let lifetime = lifetime
        let isExpired: (Entry) -> Bool = { entry in
            if entry.isCopiedRecording, Self.copyHasLapsed(entry, at: now) { return true }
            guard let lifetime else { return false }
            return entry.group == nil && now.timeIntervalSince(entry.date) >= lifetime
        }
        removeAll(where: isExpired)
        forgetRemovals(where: isExpired)
    }

    private static func copyHasLapsed(_ entry: Entry, at now: Date) -> Bool {
        now.timeIntervalSince(entry.date) >= ScreenRecordingTemporaryStore.deliveryRetentionSeconds
            || entry.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.fileSystemPath) }
    }

    /// Free space for important use on the volume holding `url`, measured at its nearest existing folder.
    nonisolated static func freeBytes(near url: URL) -> Int64? {
        var folder = url
        while !FileManager.default.fileExists(atPath: folder.fileSystemPath), folder.pathComponents.count > 1 {
            folder = folder.deletingLastPathComponent()
        }
        return try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
    }
    private var canEnqueue: Bool { acceptingWrites && !draining && pending.count + (writer == nil ? 0 : 1) < limits.pending }

    func setAcceptingWrites(_ enabled: Bool) {
        acceptingWrites = enabled
        if !enabled { invalidatePendingWrites() }
    }

    /// `savedFile` is the file a save wrote, remembered so the card can show it in Finder.
    func enqueue(_ image: NSImage, savedFile: URL? = nil) {
        enqueue(.screenshot(image), savedFile: savedFile)
    }

    func enqueue(_ image: Image, savedFile: URL? = nil) {
        enqueue(.raster(image), savedFile: savedFile)
    }

    func enqueue(_ backing: ScreenshotClipboardBacking, savedFile: URL? = nil) {
        enqueue(.backing(backing), savedFile: savedFile)
    }

    /// The shelf copies `recording.file` in the background, so it must stay in place until then.
    func enqueue(_ recording: Recording, savedFile: URL? = nil) {
        enqueue(.recording(recording), savedFile: savedFile)
    }

    private func enqueue(_ source: Source, savedFile: URL?) {
        guard canEnqueue else { return }
        pending.append(Write(id: UUID(), date: Date(), source: source, savedFile: savedFile))
        startNextWrite()
    }

    // MARK: Clipboard contents

    /// Puts copied contents on the shelf. The same contents copied again move to the front instead of appearing twice.
    /// Text and files are written at once; false means it was not taken. An image follows in the background, as screenshots do.
    @discardableResult
    func add(_ clip: ScreenshotShelfClip) -> Bool {
        guard acceptingWrites, !draining else { return false }
        let id = UUID(), date = Date()
        let text: String
        var kind = Kind.text, pathExtension = "txt"
        // A size is part of every record; text and files have none of their own.
        let size = CGSize(width: 1, height: 1)
        switch clip.content {
        case .image(let image):
            guard canEnqueue, accepts(width: image.raster.width, height: image.raster.height, size: image.size) else { return false }
            pending.append(Write(id: id, date: date, source: .raster(image), savedFile: nil, clip: clip))
            startNextWrite()
            return true
        case .text(let content): text = content
        case .link(let address, _): text = address; kind = .link
        case .file(let url, let look):
            guard let path = Self.savedPath(url), let list = try? JSONEncoder().encode([path]), list.count <= Self.fileListBytes
            else { return false }
            text = String(decoding: list, as: UTF8.self)
            kind = .file(look)
            pathExtension = "files"
        }
        if let free = freeBytes(directory), free < limits.minimumFreeBytes { forgetRemovals() }
        guard freeBytes(directory).map({ $0 >= limits.minimumFreeBytes }) ?? true else { return false }
        let files = FileManager.default
        let stage = directory.appending(path: ".pending-\(id.uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: stage) }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let data = Data(text.utf8)
            let staged = stage.appending(path: Self.stagedName(pathExtension))
            try data.write(to: staged)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.fileSystemPath)
            let write = Write(id: id, date: date, source: .clip, savedFile: nil, clip: clip)
            try publish(write, size: size, imageBytes: data.count, stage: stage, kind: kind)
            return entries.contains { $0.id == id }
        } catch {
            return false
        }
    }

    /// The whole text of a text or link entry.
    func text(for id: UUID) -> String? {
        guard let entry = entries.first(where: { $0.id == id }), entry.isText else { return nil }
        return try? String(contentsOf: entry.file, encoding: .utf8)
    }

    /// The copied files still where they were, checked on disk each time; empty when every one is gone.
    func existingFiles(for id: UUID) -> [URL] {
        guard let entry = entries.first(where: { $0.id == id }) else { return [] }
        return entry.files.filter { FileManager.default.fileExists(atPath: $0.fileSystemPath) }
    }

    /// Whether copied files, or a recording kept by reference, are all gone from where they were.
    func filesAreGone(_ entry: Entry) -> Bool { !entry.files.isEmpty && existingFiles(for: entry.id).isEmpty }

    /// What a copied file is, told from its path alone, without reading it.
    nonisolated static func look(of url: URL) -> FileLook {
        if url.hasDirectoryPath, !isPackage(url) { return .folder }
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .movie) == true { return .video }
        if type?.conforms(to: .image) == true { return .image }
        return .document
    }

    // MARK: Groups

    /// Nil when the name is empty or taken.
    @discardableResult
    func addGroup(named name: String, rule: ScreenshotShelfRule? = nil) -> ScreenshotShelfGroup? {
        guard let name = ScreenshotShelfGroup.cleaned(name), !groups.contains(where: { $0.name == name }),
              rule?.isComplete != false else { return nil }
        let group = ScreenshotShelfGroup(id: UUID(), name: name, rule: rule)
        return saveGroups(groups + [group]) ? group : nil
    }

    /// Gives a smart list a new name and rule together; a regular list has no rule to change.
    @discardableResult
    func updateSmartGroup(_ id: UUID, name: String, rule: ScreenshotShelfRule) -> Bool {
        guard let name = ScreenshotShelfGroup.cleaned(name), rule.isComplete,
              let index = groups.firstIndex(where: { $0.id == id && $0.isSmart }),
              !groups.contains(where: { $0.name == name && $0.id != id }) else { return false }
        var changed = groups
        changed[index].name = name
        changed[index].rule = rule
        return saveGroups(changed)
    }

    @discardableResult
    func renameGroup(_ id: UUID, to name: String) -> Bool {
        guard let name = ScreenshotShelfGroup.cleaned(name), let index = groups.firstIndex(where: { $0.id == id }),
              !groups.contains(where: { $0.name == name && $0.id != id }) else { return false }
        var renamed = groups
        renamed[index].name = name
        return saveGroups(renamed)
    }

    /// Takes entries into a regular list, or out of the one they are in. Those taken out count against the limits again
    /// from the next new entry on, so that taking them out never deletes them on the spot. False when any could not be moved.
    @discardableResult
    func move(_ ids: [UUID], to group: UUID?) -> Bool {
        // A smart list holds nothing of its own.
        guard group == nil || groups.contains(where: { $0.id == group && !$0.isSmart }) else { return false }
        var moved = entries
        var succeeded = true
        for index in moved.indices where ids.contains(moved[index].id) && moved[index].group != group {
            if Self.setGroup(group, on: moved[index].file) { moved[index].group = group } else { succeeded = false }
        }
        if moved != entries { entries = moved }
        return succeeded
    }

    /// Deletes a group; its entries stay on the shelf unless `includingEntries`, which can be undone like any deletion.
    @discardableResult
    func deleteGroup(_ id: UUID, includingEntries: Bool) -> Bool {
        let members = entries.filter { $0.group == id }.map(\.id)
        let succeeded = includingEntries ? remove(members) == members.count : move(members, to: nil)
        // An entry still marked with the group would bring it back on the next launch.
        return succeeded && saveGroups(groups.filter { $0.id != id })
    }

    /// The preset lists the user deleted.
    var missingPresets: [ScreenshotShelfPreset] {
        ScreenshotShelfPreset.all.filter { preset in !groups.contains { $0.id == preset.id } }
    }

    /// Brings back the preset lists the user deleted.
    @discardableResult
    func restorePresets() -> Bool {
        let missing = missingPresets
        return missing.isEmpty || saveGroups(ScreenshotShelfPreset.restoring(missing, in: groups))
    }

    /// A shelf from before the presets gets them ahead of its own lists; after that they are the user's to delete.
    private func addPresetsOnce() {
        let marker = directory.appending(path: Self.presetsFile)
        // A folder or a list of lists that could not be read may still hold the user's names, which saving would replace.
        if case .failed = Self.list(directory) { return }
        guard !groupsAreUnreadable else { return }
        guard !FileManager.default.fileExists(atPath: marker.fileSystemPath), restorePresets() else { return }
        try? Data(Self.presetsVersion.utf8).write(to: marker, options: .atomic)
    }

    private func saveGroups(_ changed: [ScreenshotShelfGroup]) -> Bool {
        do {
            let files = FileManager.default
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let url = directory.appending(path: Self.groupsFile)
            try JSONEncoder().encode(changed).write(to: url, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.fileSystemPath)
            groups = changed
            return true
        } catch {
            return false
        }
    }

    nonisolated private static func setGroup(_ group: UUID?, on file: URL) -> Bool {
        guard case .record(var record) = record(on: file) else { return false }
        record.group = group
        guard let data = try? encode(record) else { return false }
        return (try? setRecord(data, on: file)) != nil
    }

    /// Entries know their group, so a lost or damaged list of groups costs only the names.
    private func loadGroups() {
        let url = directory.appending(path: Self.groupsFile)
        let decoded = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([ScreenshotShelfGroup].self, from: $0) }
        groupsAreUnreadable = decoded == nil && FileManager.default.fileExists(atPath: url.fileSystemPath)
        groups = decoded ?? []
        for entry in entries {
            guard let id = entry.group, !groups.contains(where: { $0.id == id }) else { continue }
            groups.append(ScreenshotShelfGroup(id: id, name: L10n.text("screenshotShelf.group.unnamed")))
        }
    }

    /// The remembered save, only while a regular file is still at that path.
    func existingSavedFile(for id: UUID) -> URL? {
        // Checked on disk each time: URL resource values are cached and would outlive a move or delete.
        var isDirectory: ObjCBool = false
        guard let url = entries.first(where: { $0.id == id })?.savedFile,
              FileManager.default.fileExists(atPath: url.fileSystemPath, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return url
    }

    /// What Show in Finder selects: the user's saved copy while it exists, otherwise the archived PNG.
    func revealableFile(for id: UUID) -> URL? {
        guard entries.contains(where: { $0.id == id }) else { return nil }
        if let saved = existingSavedFile(for: id) { return saved }
        guard let archived = file(for: id) else { return nil }
        return FileManager.default.fileExists(atPath: archived.fileSystemPath) ? archived : nil
    }

    nonisolated private static func savedPath(_ url: URL?) -> String? {
        guard let url, url.isFileURL else { return nil }
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return path.hasPrefix("/") && path.utf8.count < Int(PATH_MAX) ? path : nil
    }

    nonisolated private static func encode(_ record: Record) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let data = try encoder.encode(record)
        guard data.count <= recordByteLimit else { throw CocoaError(.fileWriteUnknown) }
        return data
    }

    private func accepts(width: Int, height: Int, size: CGSize) -> Bool {
        limits.accepts(width: width, height: height)
            && size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private func rasterize(_ source: Source) -> Image? {
        let image: Image
        switch source {
        case .raster(let raster):
            image = raster
        case .screenshot(let screenshot):
            guard let raster = ScreenshotSaving.cgImage(screenshot) else { return nil }
            image = Image(raster: raster, size: screenshot.size)
        case .backing, .recording, .clip:
            return nil
        }
        guard accepts(width: image.raster.width, height: image.raster.height, size: image.size) else { return nil }
        return image
    }

    private func acceptedBacking(_ source: Source) -> ScreenshotClipboardBacking? {
        guard case .backing(let backing) = source,
              accepts(width: backing.pixelWidth, height: backing.pixelHeight, size: backing.size)
        else { return nil }
        return backing
    }

    /// A normal quit stops accepting new exports but lets already accepted work finish.
    func drain() async {
        draining = true
        await waitForWrites()
    }

    func waitForWrites() async {
        while let writer { await writer.value }
    }

    func stopPendingWrites() {
        draining = true
        invalidatePendingWrites()
        forgetRemovals()
    }

    /// The pixel size of the entry's cached thumbnail, read from the file's header; nil until one is drawn.
    func thumbnailSize(for entry: Entry) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(thumbnailFile(entry.id) as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    func thumbnailURL(for entry: Entry) -> URL {
        thumbnailFile(entry.id)
    }

    /// The picture a card shows: the cached thumbnail, nil when it has to be drawn again, or the text on a sheet of paper.
    /// On the line, files show their icon over their name once the icon is drawn.
    func thumbnail(for entry: Entry, paper: ScreenshotShelfPaper.Layout = .card) -> NSImage? {
        if entry.isText { return ScreenshotShelfPaper.image(for: entry, layout: paper) }
        let cached = NSImage(contentsOf: thumbnailFile(entry.id))
        guard paper == .hanging, entry.fileLook != nil || entry.isRecording, let cached else { return cached }
        if entry.fileLook?.isMedia != false { return ScreenshotShelfPaper.mediaCover(cached, isGone: filesAreGone(entry)) }
        return ScreenshotShelfPaper.fileCard(for: entry, icon: cached, isGone: filesAreGone(entry))
    }

    /// Draws a purged thumbnail again from the entry's file, off the main actor; nil when the entry is gone or unreadable.
    func restoreThumbnail(for entry: Entry) async -> URL? {
        guard !entry.isText else { return nil }
        let destination = thumbnailFile(entry.id)
        if FileManager.default.fileExists(atPath: destination.fileSystemPath) { return destination }
        let source = entry.media, folder = thumbnails, files = entry.files, look = entry.fileLook
        let stage = folder.appending(path: ".pending-\(UUID().uuidString).png")
        let drawn = await Task.detached(priority: .utility) { () -> Bool in
            let cover = if let look { await Self.makeFileCover(for: files, look: look) } else { await Self.makeCover(for: source) }
            guard let thumbnail = cover else { return false }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try Self.writePNG(thumbnail, to: stage)
                return true
            } catch {
                return false
            }
        }.value
        // Published only while the entry remains, so a thumbnail drawn during a delete or clear does not outlive it.
        guard drawn, entries.contains(where: { $0.id == entry.id }),
              (try? FileManager.default.replaceItemAt(destination, withItemAt: stage)) != nil else {
            try? FileManager.default.removeItem(at: stage)
            return nil
        }
        return destination
    }

    func makeDragExport(for id: UUID, temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> ScreenshotShelfDragExport {
        guard let entry = entries.first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
        if entry.fileLook != nil { return try ScreenshotShelfDragExport(references: existingFiles(for: id)) }
        return try ScreenshotShelfDragExport(source: entry.media, filename: Self.deliveredFilename(for: entry),
                                            text: text(for: id), isLink: entry.kind == .link, temporaryDirectory: temporaryDirectory)
    }

    /// Copies for handing over several entries at once, or none if any fails. Names carry the time of delivery, so they are
    /// numbered: files of one name would replace each other in a folder, and the numbers keep the picked order there.
    func makeExports(for ids: [UUID], temporaryDirectory: URL = FileManager.default.temporaryDirectory) throws -> [ScreenshotShelfDragExport] {
        guard ids.count > 1 else { return try ids.map { try makeDragExport(for: $0, temporaryDirectory: temporaryDirectory) } }
        var exports: [ScreenshotShelfDragExport] = []
        do {
            for (index, id) in ids.enumerated() {
                guard let entry = entries.first(where: { $0.id == id }) else { throw CocoaError(.fileNoSuchFile) }
                // The user's own files go as they are, under their own names.
                if entry.fileLook != nil {
                    exports.append(try ScreenshotShelfDragExport(references: existingFiles(for: id)))
                    continue
                }
                let name = Self.deliveredFilename(for: entry) as NSString
                let number = String(format: "%0\(String(ids.count).count)d", index + 1)
                exports.append(try ScreenshotShelfDragExport(
                    source: entry.media, filename: "\(name.deletingPathExtension)_\(number).\(name.pathExtension)",
                    text: text(for: id), isLink: entry.kind == .link, temporaryDirectory: temporaryDirectory))
            }
        } catch {
            exports.forEach { $0.cancel() }
            throw error
        }
        return exports
    }

    /// The name a copied or dragged file carries, matching what the same output would be called elsewhere in Seven.
    static func deliveredFilename(for entry: Entry) -> String {
        switch entry.kind {
        case .screenshot, .picture: ScreenshotSaving.filename(format: .png)
        case .text, .link:
            (ScreenshotSaving.filename(date: entry.date, format: .png) as NSString).deletingPathExtension + ".txt"
        case .recording(let format, _): ScreenRecordingFormatting.defaultFilename(format: format, date: entry.date)
        case .file: entry.files.first?.lastPathComponent ?? ""
        }
    }

    func pixelDimensions(for id: UUID) -> CGSize? {
        guard let entry = entries.first(where: { $0.id == id }) else { return nil }
        if entry.isRecording { return entry.size }
        guard entry.isImage else { return nil }
        guard let source = CGImageSourceCreateWithURL(entry.file as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: width, height: height)
    }

    func image(for id: UUID) -> NSImage? {
        guard let entry = entries.first(where: { $0.id == id }), entry.isImage,
              let source = CGImageSourceCreateWithURL(entry.file as CFURL, nil),
              let raster = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: raster, size: entry.size)
    }

    /// Deletes entries the way a user does it: together, and so that `undoRemoval` can bring them back. Returns how many went.
    func remove(_ ids: [UUID]) -> Int {
        var held: [Removed] = []
        var gone = 0
        // Changed together, so the shelf hears of it once.
        var kept = entries
        for id in ids {
            guard let index = kept.firstIndex(where: { $0.id == id }) else { continue }
            let entry = kept[index]
            let name = entry.file.deletingLastPathComponent().appending(path: Self.heldName())
            do {
                try FileManager.default.moveItem(at: entry.file, to: name)
                held.append(Removed(entry: entry, held: name))
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                try? FileManager.default.removeItem(at: thumbnailFile(id))
            } catch { continue }
            kept.remove(at: index)
            gone += 1
        }
        if gone > 0 { entries = kept }
        if !held.isEmpty { removals.append(held) }
        return gone
    }

    var canUndoRemoval: Bool { !removals.isEmpty }

    /// Puts the latest deletion back where it was and returns its entries. The shelf may then hold more than its limit
    /// until something new arrives, since an undo must not cost another entry. Files that cannot return stay undoable.
    func undoRemoval() -> [UUID] {
        guard let latest = removals.popLast() else { return [] }
        var restored: [Entry] = [], left: [Removed] = []
        for item in latest {
            do {
                try FileManager.default.moveItem(at: item.held, to: item.entry.file)
                var entry = item.entry
                // Its group may have been deleted since.
                if let group = entry.group, !groups.contains(where: { $0.id == group }), Self.setGroup(nil, on: entry.file) { entry.group = nil }
                restored.append(entry)
            } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
                try? FileManager.default.removeItem(at: thumbnailFile(item.entry.id))
            } catch { left.append(item) }
        }
        if !left.isEmpty { removals.append(left) }
        if !restored.isEmpty { entries = (entries + restored).sorted(by: Self.isNewer) }
        return restored.map(\.id)
    }

    /// Gives up on undoing and frees the space the deleted files take.
    private func forgetRemovals(where matches: (Entry) -> Bool = { _ in true }) {
        for item in removals.joined() where matches(item.entry) {
            try? FileManager.default.removeItem(at: item.held)
            try? FileManager.default.removeItem(at: thumbnailFile(item.entry.id))
        }
        removals = removals.map { $0.filter { !matches($0.entry) } }.filter { !$0.isEmpty }
    }

    nonisolated private static func isNewer(_ first: Entry, _ second: Entry) -> Bool {
        first.date == second.date ? first.id.uuidString > second.id.uuidString : first.date > second.date
    }

    /// Whatever carries this name is removed at launch.
    nonisolated private static func heldName() -> String { ".deleted-\(UUID().uuidString)" }

    @discardableResult
    func delete(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return true }
        let result = discardFiles(of: entries[index])
        if result != .failed { entries.remove(at: index) }
        return result == .removed
    }

    /// Removes an entry's files; the caller takes it off `entries`, so that removing many publishes once.
    private func discardFiles(of entry: Entry) -> Removal {
        let result = discard(entry.file)
        if result != .failed { try? FileManager.default.removeItem(at: thumbnailFile(entry.id)) }
        return result
    }

    /// Deletes every entry that `matches` for good; false when one of them could not be removed completely.
    @discardableResult
    private func removeAll(where matches: (Entry) -> Bool) -> Bool {
        var succeeded = true
        var gone = Set<UUID>()
        for entry in entries where matches(entry) {
            let result = discardFiles(of: entry)
            if result != .failed { gone.insert(entry.id) }
            if result != .removed { succeeded = false }
        }
        if !gone.isEmpty { entries.removeAll { gone.contains($0.id) } }
        return succeeded
    }

    /// Removes for good what a view of the shelf holds. Entries in groups stay unless their own group is cleared.
    @discardableResult
    func clear(_ filter: ScreenshotShelfFilter = .all) -> Bool {
        if filter == .all { invalidatePendingWrites() }
        // Clearing asks first and is final, for what was deleted before it too.
        let groups = groups
        let now = Date()
        let clears = { (entry: Entry) in filter.clears(entry, in: groups, now: now) }
        forgetRemovals(where: clears)
        let succeeded = removeAll(where: clears)
        return filter == .all ? removeUnreadableEntries() && succeeded : succeeded
    }

    /// Entry files skipped as unreadable at launch would otherwise return on a later launch. Only names the shelf gave are
    /// touched, and nothing that is, or could be, in a group.
    private func removeUnreadableEntries() -> Bool {
        let listed = Set(entries.map { $0.file.lastPathComponent })
        var succeeded = true
        switch Self.list(directory) {
        case .items(let items):
            for item in items where !listed.contains(item.lastPathComponent) {
                switch Self.entryFile(item) {
                case .yes:
                    if !groups.isEmpty {
                        switch Self.record(on: item) {
                        case .record(let record) where record.group != nil: continue
                        case .unreadable: succeeded = false; continue
                        case .record, .invalid: break
                        }
                    }
                    if discard(item) != .removed { succeeded = false }
                case .no: break
                case .unknown: succeeded = false
                }
            }
        case .missing: break
        case .failed: succeeded = false
        }
        return succeeded
    }

    private func invalidatePendingWrites() {
        revision = UUID()
        pending.removeAll()
        writer?.cancel()
    }

    private func startNextWrite() {
        guard writer == nil, !pending.isEmpty else { return }
        let write = pending.removeFirst()
        let revision = revision
        let stage = directory.appending(path: ".pending-\(write.id.uuidString)", directoryHint: .isDirectory)
        let prepare = prepare
        let byteLimit = limits.entryBytes
        let freeBytes = freeBytes
        let minimumFreeBytes = limits.minimumFreeBytes
        writer = Task { [self] in
            defer {
                try? FileManager.default.removeItem(at: stage)
                writer = nil
                startNextWrite()
            }
            if case .recording(let recording) = write.source {
                await writeRecording(write, recording, stage: stage, revision: revision)
                return
            }
            // An unknown free space does not block writing; a known low one pauses collection until space returns.
            if let free = freeBytes(directory), free < minimumFreeBytes { forgetRemovals() }
            guard !Task.isCancelled, freeBytes(directory).map({ $0 >= minimumFreeBytes }) ?? true else { return }
            // Long screenshots stay banded: flattening one would hold the main actor for the whole image.
            let bands = streamedBands(write.source)
            let backing = bands == nil ? acceptedBacking(write.source) : nil
            let image = bands == nil && backing == nil ? rasterize(write.source) : nil
            guard bands != nil || backing != nil || image != nil else { return }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
                let size: CGSize
                let imageBytes: Int
                if let bands {
                    size = bands.size
                    imageBytes = try await Self.stream(bands, stage: stage, limit: byteLimit)
                } else if let backing {
                    size = backing.size
                    imageBytes = try await Self.runDetachedPrepare {
                        try await Self.prepare(backing, stage: stage, limit: byteLimit)
                    }
                } else if let image {
                    size = image.size
                    imageBytes = try await Self.runDetachedPrepare {
                        try await prepare(image, stage, byteLimit)
                    }
                } else {
                    return
                }
                guard !Task.isCancelled, revision == self.revision, acceptingWrites,
                      imageBytes > 0, imageBytes <= byteLimit else { return }
                try publish(write, size: size, imageBytes: imageBytes, stage: stage, kind: write.clip == nil ? .screenshot : .picture)
            } catch {
                // Archiving does not change the outcome of the user's copy, save, or pin.
            }
        }
    }

    /// A recording is kept by where it is: the delivery file for a copy, the user's file for a save. Only its path and
    /// cover are written, so the shelf holds no second copy of a large file.
    private func writeRecording(_ write: Write, _ recording: Recording, stage: URL, revision: UUID) async {
        let files = FileManager.default
        guard !Task.isCancelled, let size = try? Self.fileSize(recording.file), size > 0,
              let path = Self.savedPath(recording.file), let list = try? JSONEncoder().encode([path]),
              list.count <= Self.fileListBytes else { return }
        if let free = freeBytes(directory), free < limits.minimumFreeBytes { forgetRemovals() }
        guard freeBytes(directory).map({ $0 >= limits.minimumFreeBytes }) ?? true else { return }
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try files.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let staged = stage.appending(path: Self.stagedName("files"))
            try list.write(to: staged)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staged.fileSystemPath)
            let source = recording.file
            let cover = await Task.detached(priority: .utility) { await Self.makeCover(for: source) }.value
            if let cover { try? Self.writePNG(cover, to: stage.appending(path: "Thumbnail.png")) }
            guard !Task.isCancelled, revision == self.revision, acceptingWrites else { return }
            try publish(write, size: recording.pixelSize, imageBytes: list.count, stage: stage,
                        kind: .recording(recording.format, seconds: recording.seconds))
        } catch {
            // Archiving does not change the outcome of the user's copy or save.
        }
    }

    /// The staged file becomes the entry in one rename; its thumbnail then moves to the cache, and missing it only costs a redraw.
    private func publish(_ write: Write, size: CGSize, imageBytes: Int, stage: URL, kind: Kind = .screenshot) throws {
        let savedPath = Self.savedPath(write.savedFile)
        var record = Record(date: write.date, size: size, savedPath: savedPath)
        var excerpt: String?
        let pathExtension: String
        switch kind {
        case .screenshot:
            pathExtension = "png"
        case .picture:
            pathExtension = "png"
            record.content = "image"
        case .text, .link:
            pathExtension = "txt"
            record.content = kind == .link ? "link" : "text"
            switch write.clip?.content {
            case .text(let text): excerpt = Self.excerpt(of: Data(text.utf8.prefix(Self.excerptBytes)))
            case .link(let address, let title):
                excerpt = address
                record.title = title.map { Self.excerpt(of: Data($0.utf8.prefix(Self.titleBytes))) }
            case .image, .file, nil: break
            }
        case .recording(let format, let seconds):
            pathExtension = "files"
            record.content = "recording"
            record.format = format.rawValue
            record.seconds = seconds
        case .file(let look):
            pathExtension = "files"
            record.content = "files"
            record.look = Self.name(of: look)
        }
        // The same contents copied before leave their place, and pass on their group.
        // Files are fingerprinted by their paths, so the same path copied as text is told apart by its kind.
        let earlier = write.clip.flatMap { clip in
            entries.first { $0.isFromClipboard && $0.digest == clip.digest && $0.kind.isFile == kind.isFile }
        }
        record.source = write.clip?.source.map { Self.excerpt(of: Data($0.utf8.prefix(Self.sourceBytes))) }
        record.sourceBundle = write.clip?.sourceBundle.flatMap { $0.utf8.count <= Self.bundleBytes ? $0 : nil }
        record.digest = write.clip?.digest
        record.group = earlier?.group
        let metadata = try Self.encode(record)
        if pathExtension == "png" { guard imageBytes + metadata.count <= limits.entryBytes else { return } }
        let staged = stage.appending(path: Self.stagedName(pathExtension))
        try Self.setRecord(metadata, on: staged)
        let destination = directory.appending(path: Self.fileName(date: write.date, id: write.id, extension: pathExtension))
        try FileManager.default.moveItem(at: staged, to: destination)
        // After the entry exists, so a failed rename leaves no thumbnail behind in the cache.
        moveThumbnail(stage.appending(path: "Thumbnail.png"), for: write.id)
        let bytes = Int64((try? Self.fileSize(destination)) ?? imageBytes)
        var files: [URL] = []
        if case .file(let url, _) = write.clip?.content { files = [url.standardizedFileURL] }
        if case .recording(let recording) = write.source { files = [recording.file.standardizedFileURL] }
        let entry = Entry(id: write.id, date: write.date, size: size, savedFile: savedPath.map { URL(filePath: $0) }, file: destination,
                          kind: kind, bytes: bytes, excerpt: excerpt, title: record.title, source: record.source,
                          sourceBundle: record.sourceBundle, digest: record.digest, group: record.group, files: files)
        var kept = entries
        if let earlier, discard(earlier.file) != .failed {
            try? FileManager.default.removeItem(at: thumbnailFile(earlier.id))
            kept.removeAll { $0.id == earlier.id }
        }
        entries = evicting([entry] + kept)
        // Eviction that could not remove older entries removes the new one, so the limit still holds.
        if entry.group == nil, keptCount > limits.count { _ = delete(write.id) }
    }

    /// Text cut at a byte count may end inside a character, which is left out.
    nonisolated private static func excerpt(of data: Data) -> String {
        for length in stride(from: data.count, through: max(0, data.count - 3), by: -1) {
            if let text = String(data: data.prefix(length), encoding: .utf8) { return text }
        }
        return ""
    }

    nonisolated private static func stagedName(_ pathExtension: String) -> String {
        switch pathExtension {
        case "png": "Image.png"
        case "txt": "Text.txt"
        case "files": "Files.files"
        default: "Recording.\(pathExtension)"
        }
    }

    private func trim() {
        let kept = evicting(entries)
        if kept.count != entries.count { entries = kept }
    }

    /// `list` without its oldest counted entries beyond the limit, stopping at one that refuses to go. Works on a copy so
    /// that the shelf hears of the change once.
    private func evicting(_ list: [Entry]) -> [Entry] {
        var list = list
        while list.count(where: Self.isLimited) > limits.count, let oldest = list.lastIndex(where: Self.isLimited) {
            guard discardFiles(of: list[oldest]) != .failed else { break }
            list.remove(at: oldest)
        }
        return list
    }

    private func file(for id: UUID) -> URL? {
        entries.first(where: { $0.id == id })?.file
    }

    private func thumbnailFile(_ id: UUID) -> URL {
        thumbnails.appending(path: "\(id.uuidString).png")
    }

    private func moveThumbnail(_ source: URL, for id: UUID) {
        let files = FileManager.default
        guard files.fileExists(atPath: source.fileSystemPath) else { return }
        do {
            try files.createDirectory(at: thumbnails, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            _ = try files.replaceItemAt(thumbnailFile(id), withItemAt: source)
        } catch {
            // The card draws the thumbnail again from the entry's file.
        }
    }

    nonisolated private static let fileDateFormat: Date.VerbatimFormatStyle = .init(
        format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian))

    /// A readable time first so the folder lists in order, then the identifier that keeps names unique.
    nonisolated static func fileName(date: Date, id: UUID, extension pathExtension: String) -> String {
        "\(date.formatted(fileDateFormat))-\(id.uuidString).\(pathExtension)"
    }

    nonisolated private static let entryExtensions: Set<String> = ["png", "mp4", "gif", "txt", "files"]

    /// The identifier in an entry's file name, which ends with `-<UUID>` and one of the extensions above.
    nonisolated private static func entryID(fileName name: String) -> UUID? {
        guard !name.hasPrefix("."), let dot = name.lastIndex(of: "."),
              entryExtensions.contains(String(name[name.index(after: dot)...])) else { return nil }
        let stem = name[..<dot]
        guard stem.count == 52 else { return nil }
        // The time prefix `yyyyMMdd-HHmmss-` written by `fileName(date:id:extension:)`.
        let prefix = Array(stem.prefix(16))
        guard prefix.enumerated().allSatisfy({ index, character in
            index == 8 || index == 15 ? character == "-" : character.isASCII && character.isNumber
        }) else { return nil }
        let raw = String(stem.suffix(36))
        guard let id = UUID(uuidString: raw), id.uuidString == raw else { return nil }
        return id
    }

    private enum Match {
        case yes
        case no
        /// The name fits but the system could not say what the item is.
        case unknown
    }

    /// A shelf entry: named by `fileName(date:id:extension:)` and a regular file, never a folder or a link.
    nonisolated private static func entryFile(_ item: URL) -> Match {
        guard entryID(fileName: item.lastPathComponent) != nil else { return .no }
        guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return .unknown }
        return values.isRegularFile == true && values.isSymbolicLink != true ? .yes : .no
    }

    /// Renaming out of the catalog prevents a partially removed entry from reappearing on launch.
    private func discard(_ url: URL) -> Removal {
        let files = FileManager.default
        let discarded = url.deletingLastPathComponent().appending(path: Self.heldName())
        do {
            try files.moveItem(at: url, to: discarded)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return .removed
        } catch {
            return .failed
        }
        do {
            try files.removeItem(at: discarded)
            return .removed
        } catch {
            // The tombstone is no longer visible and is retried on the next launch.
            return .staged
        }
    }

    private func load() {
        let files = FileManager.default
        let items: [URL]
        switch Self.list(directory) {
        case .items(let listed): items = listed
        case .missing: removeOrphanedThumbnails(); return
        case .failed: return
        }
        entries = items.compactMap { item in
            let name = item.lastPathComponent
            if name.hasPrefix(".pending-") || name.hasPrefix(".deleted-") {
                try? files.removeItem(at: item)
                return nil
            }
            // Only the shelf's own regular files are entries; anything else with a similar name is left alone.
            guard Self.entryFile(item) == .yes, let id = Self.entryID(fileName: name) else { return nil }
            // A file that cannot be read right now stays for the next launch; only a known-bad one is removed.
            guard let bytes = try? Self.fileSize(item), case let read = Self.record(on: item), read != .unreadable else { return nil }
            guard bytes > 0, case .record(let record) = read, record.size.width > 0, record.size.height > 0,
                  let kind = Self.kind(of: record, pathExtension: item.pathExtension),
                  item.pathExtension != "png" || bytes < limits.entryBytes else {
                _ = discard(item)
                return nil
            }
            let excerpt = item.pathExtension == "txt" ? Self.readExcerpt(item) : nil
            var paths: [URL] = []
            if item.pathExtension == "files" {
                guard bytes <= Self.fileListBytes, let data = try? Data(contentsOf: item),
                      let list = try? JSONDecoder().decode([String].self, from: data), !list.isEmpty,
                      list.allSatisfy({ $0.hasPrefix("/") }) else {
                    _ = discard(item)
                    return nil
                }
                paths = list.map { URL(filePath: $0) }
            }
            return Entry(id: id, date: record.date, size: record.size,
                         savedFile: Self.savedPath(record.savedPath.map { URL(filePath: $0) }).map { URL(filePath: $0) },
                         file: directory.appending(path: name), kind: kind, bytes: Int64(bytes), excerpt: excerpt,
                         title: record.title, source: record.source, sourceBundle: record.sourceBundle, digest: record.digest,
                         group: record.group, files: paths)
        }.sorted(by: Self.isNewer)
        loadGroups()
        trim()
        removeOrphanedThumbnails()
    }

    nonisolated private static func readExcerpt(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: excerptBytes)).map(excerpt(of:))
    }

    /// Thumbnails of entries that are gone, and drawings an interrupted launch left half done.
    private func removeOrphanedThumbnails() {
        guard case .items(let items) = Self.list(thumbnails) else { return }
        let present = Set(entries.map(\.id))
        for item in items {
            let name = item.lastPathComponent
            let id = name.hasSuffix(".png") ? UUID(uuidString: String(name.dropLast(4))) : nil
            let staged = name.hasPrefix(".pending-") && name.hasSuffix(".png")
                && UUID(uuidString: String(name.dropFirst(9).dropLast(4))).map { "\($0.uuidString)" == String(name.dropFirst(9).dropLast(4)) } == true
            let orphaned = staged || id.map { !present.contains($0) && "\($0.uuidString).png" == name } == true
            guard orphaned, (try? item.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// Builds before the single-file layout kept one folder per screenshot. Those entries are not carried over: the shelf
    /// holds output that was already copied, saved or pinned, so the old folder is removed whole on launch.
    private func removeLegacyDirectory() {
        guard let legacyDirectory else { return }
        try? FileManager.default.removeItem(at: legacyDirectory)
    }

    private enum Listing {
        case items([URL])
        case missing
        case failed
    }

    nonisolated private static func list(_ folder: URL) -> Listing {
        do {
            return .items(try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]))
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .failed
        }
    }

    /// A file's kind must agree with its extension, so a renamed or mislabeled file is not offered as the other kind.
    nonisolated private static func kind(of record: Record, pathExtension: String) -> Kind? {
        if let content = record.content {
            return switch (content, pathExtension) {
            case ("text", "txt"): .text
            case ("link", "txt"): .link
            case ("image", "png"): .picture
            case ("files", "files"): look(named: record.look).map { .file($0) }
            case ("recording", "files"): recording(record)
            default: nil
            }
        }
        guard record.format != nil else { return pathExtension == "png" ? .screenshot : nil }
        // Collected before recordings were kept by reference: the shelf's own copy, named for its format.
        return recording(record).flatMap { kind in
            if case .recording(let format, _) = kind, format.fileExtension == pathExtension { kind } else { nil }
        }
    }

    nonisolated private static func recording(_ record: Record) -> Kind? {
        guard let raw = record.format, let format = ScreenRecordingExportFormat(rawValue: raw),
              let seconds = record.seconds, seconds.isFinite, seconds >= 0 else { return nil }
        return .recording(format, seconds: seconds)
    }

    nonisolated private static func name(of look: FileLook) -> String {
        switch look {
        case .document: "document"
        case .folder: "folder"
        case .image: "image"
        case .video: "video"
        }
    }

    /// Entries kept by earlier trial builds as several files at once show as one document.
    nonisolated private static func look(named name: String?) -> FileLook? {
        switch name {
        case "document", "several": .document
        case "folder": .folder
        case "image": .image
        case "video": .video
        default: nil
        }
    }

    nonisolated private static func setRecord(_ data: Data, on url: URL) throws {
        let result = data.withUnsafeBytes { bytes in
            setxattr(url.fileSystemPath, recordAttribute, bytes.baseAddress, bytes.count, 0, XATTR_NOFOLLOW)
        }
        guard result == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private enum RecordRead: Equatable {
        case record(Record)
        /// Missing, oversized or not a record: the entry is incomplete.
        case invalid
        /// The system refused the read, which may pass; the entry is kept.
        case unreadable
    }

    nonisolated private static func record(on url: URL) -> RecordRead {
        let path = url.fileSystemPath
        let length = getxattr(path, recordAttribute, nil, 0, 0, XATTR_NOFOLLOW)
        if length < 0 { return errno == ENOATTR ? .invalid : .unreadable }
        guard (1...recordByteLimit).contains(length) else { return .invalid }
        var data = Data(count: length)
        let read = data.withUnsafeMutableBytes { getxattr(path, recordAttribute, $0.baseAddress, length, 0, XATTR_NOFOLLOW) }
        if read < 0 { return .unreadable }
        guard read == length, let record = try? JSONDecoder().decode(Record.self, from: data) else { return .invalid }
        return .record(record)
    }

    /// Copies handed to other apps carry the file alone: the record holds the path of the user's saved copy.
    nonisolated static func removeRecord(from url: URL) throws {
        guard removexattr(url.fileSystemPath, recordAttribute, XATTR_NOFOLLOW) == 0 || errno == ENOATTR else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    nonisolated private static func fileSize(_ url: URL) throws -> Int {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        return values.isRegularFile == true && values.isSymbolicLink != true ? values.fileSize ?? 0 : 0
    }

    private func streamedBands(_ source: Source) -> ScreenshotBandImage? {
        guard case .screenshot(let screenshot) = source, let bands = screenshot.screenshotBands,
              accepts(width: bands.width, height: bands.height, size: bands.size)
        else { return nil }
        return bands
    }

    private static func runDetachedPrepare(_ work: @escaping @Sendable () async throws -> Int) async throws -> Int {
        let job = Task.detached(priority: .utility) { try await work() }
        return try await withTaskCancellationHandler {
            try await job.value
        } onCancel: {
            job.cancel()
        }
    }

    /// Encodes one band at a time and yields the main actor between short slices, so the interface stays responsive.
    private static func stream(_ bands: ScreenshotBandImage, stage: URL, limit: Int) async throws -> Int {
        let url = stage.appending(path: "Image.png")
        let writer = try ScreenshotStreamingPNG.Writer(bands, to: url, thumbnailSide: thumbnailSide)
        let clock = ContinuousClock()
        var slice = clock.now
        while try writer.writeNextBand() {
            guard writer.bytesWritten < limit else { throw CocoaError(.fileWriteOutOfSpace) }
            if clock.now - slice > .milliseconds(8) {
                try await Task.sleep(for: .milliseconds(1))
                slice = clock.now
            }
        }
        try writer.finish()
        let bytes = try fileSize(url)
        guard bytes > 0, bytes < limit, let thumbnail = writer.thumbnail?.makeImage() else {
            throw CocoaError(.fileWriteOutOfSpace)
        }
        let thumbnailURL = stage.appending(path: "Thumbnail.png")
        try writePNG(thumbnail, to: thumbnailURL)
        return bytes + (try fileSize(thumbnailURL))
    }

    nonisolated private static let thumbnailSide = ScreenshotClipboardBacking.thumbnailSide

    nonisolated static func prepare(_ backing: ScreenshotClipboardBacking, stage: URL, limit: Int) async throws -> Int {
        try Task.checkCancellation()
        guard let pngData = backing.obtainPNGData() else { throw CocoaError(.fileWriteUnknown) }
        guard !pngData.isEmpty, pngData.count < limit else { throw CocoaError(.fileWriteOutOfSpace) }
        let url = stage.appending(path: "Image.png")
        try pngData.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.fileSystemPath)
        try Task.checkCancellation()
        if let thumbnail = backing.encodedThumbnail {
            let thumbnailURL = stage.appending(path: "Thumbnail.png")
            try writePNG(thumbnail, to: thumbnailURL)
            return pngData.count + (try fileSize(thumbnailURL))
        }
        let noCache: [CFString: Any] = [kCGImageSourceShouldCache: false]
        let source = CGImageSourceCreateWithData(pngData as CFData, noCache as CFDictionary)
        return try writeThumbnail(from: source, stage: stage, imageBytes: pngData.count)
    }

    nonisolated static func prepare(_ image: Image, stage: URL, limit: Int) async throws -> Int {
        try Task.checkCancellation()
        let url = stage.appending(path: "Image.png")
        let densityX = Double(image.raster.width) / image.size.width * 72
        let densityY = Double(image.raster.height) / image.size.height * 72
        try writePNG(image.raster, to: url, options: [
            kCGImagePropertyDPIWidth: densityX,
            kCGImagePropertyDPIHeight: densityY
        ])
        let bytes = try fileSize(url)
        guard bytes > 0, bytes < limit else { throw CocoaError(.fileWriteOutOfSpace) }
        try Task.checkCancellation()
        let noCache: [CFString: Any] = [kCGImageSourceShouldCache: false]
        let source = CGImageSourceCreateWithURL(url as CFURL, noCache as CFDictionary)
        return try writeThumbnail(from: source, stage: stage, imageBytes: bytes)
    }

    /// The card picture: a scaled screenshot or picture, or the first frame of a video.
    nonisolated static func makeCover(for file: URL) async -> CGImage? {
        if UTType(filenameExtension: file.pathExtension)?.conforms(to: .movie) == true {
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: file))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: thumbnailSide, height: thumbnailSide)
            return try? await generator.image(at: .zero).image
        }
        let noCache: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, noCache as CFDictionary) else { return nil }
        return makeThumbnail(source)
    }

    /// What a copied file looks like: a picture or video as itself, read from the file, which in a protected folder makes the
    /// system ask once for that folder; the icon of its kind when that fails or for other files.
    nonisolated static func makeFileCover(for files: [URL], look: FileLook) async -> CGImage? {
        if look.isMedia, let file = files.first, let cover = await makeCover(for: file) { return cover }
        return fileIcon(files.first, look: look, side: thumbnailSide)
    }

    nonisolated private static func fileIcon(_ file: URL?, look: FileLook?, side: Int) -> CGImage? {
        guard let file else { return nil }
        let isFolder = look == .folder || (file.hasDirectoryPath && !isPackage(file))
        let type = isFolder ? UTType.folder : isPackage(file) ? UTType(filenameExtension: file.pathExtension, conformingTo: .package)
            : UTType(filenameExtension: file.pathExtension)
        var rect = CGRect(x: 0, y: 0, width: side, height: side)
        return NSWorkspace.shared.icon(for: type ?? .data).cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    /// A folder the system shows as one file, such as an app, known by its extension.
    nonisolated private static func isPackage(_ url: URL) -> Bool {
        guard !url.pathExtension.isEmpty, let type = UTType(filenameExtension: url.pathExtension, conformingTo: .package) else { return false }
        return !type.isDynamic
    }

    nonisolated private static func makeThumbnail(_ source: CGImageSource) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: thumbnailSide,
            kCGImageSourceShouldCache: false
        ] as CFDictionary)
    }

    nonisolated private static func writeThumbnail(from source: CGImageSource?, stage: URL, imageBytes: Int) throws -> Int {
        guard let source, let thumbnail = makeThumbnail(source) else { throw CocoaError(.fileReadCorruptFile) }
        let thumbnailURL = stage.appending(path: "Thumbnail.png")
        try writePNG(thumbnail, to: thumbnailURL)
        return imageBytes + (try fileSize(thumbnailURL))
    }

    nonisolated private static func writePNG(_ image: CGImage, to url: URL, options: [CFString: Any] = [:]) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.fileSystemPath)
    }
}
