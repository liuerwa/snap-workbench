import AppKit

struct HistoryEntry: Identifiable, Equatable {
    let id: String
    let createdAt: Date
    let fileURL: URL
}

/// The only persistent image location used by this module is Application Support.
/// Disabling history stops new writes; existing history remains available to delete.
@MainActor
final class HistoryStore {
    static let shared = HistoryStore()
    static let pins = HistoryStore(directoryURL: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SnapWorkbench/Pins", isDirectory: true), enabledPreference: "pinHistoryEnabled")
    static let enabledKey = "historyEnabled"
    static let didChangeNotification = Notification.Name("SnapWorkbench.HistoryStore.didChange")

    let directoryURL: URL
    let maximumCount: Int
    private(set) var entries: [HistoryEntry] = []
    private(set) var lastError: String?
    private let enabledPreference: String
    private let defaults: UserDefaults
    private let fileManager: FileManager

    var isEnabled: Bool {
        get { defaults.bool(forKey: enabledPreference) }
        set {
            defaults.set(newValue, forKey: enabledPreference)
            notifyChange()
        }
    }

    /// An injectable directory and defaults suite keep tests out of the user's history.
    init(directoryURL: URL? = nil, defaults: UserDefaults = .standard,
         maximumCount: Int = 100, fileManager: FileManager = .default, enabledPreference: String = "historyEnabled") {
        self.enabledPreference = enabledPreference
        self.defaults = defaults
        self.maximumCount = max(1, maximumCount)
        self.fileManager = fileManager
        self.directoryURL = directoryURL ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SnapWorkbench", isDirectory: true)
            .appendingPathComponent("History", isDirectory: true)
        refresh(notify: false)
    }

    func add(image: NSImage) {
        guard isEnabled else { return }
        guard let data = image.pngData else {
            lastError = "无法转换图片，未保存到历史。"
            notifyChange()
            return
        }
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let milliseconds = Int64(Date().timeIntervalSince1970 * 1000)
            let filename = "snapshot-\(milliseconds)-\(UUID().uuidString).png"
            let url = directoryURL.appendingPathComponent(filename)
            try data.write(to: url, options: .atomic)
            refresh(notify: false)
        } catch {
            lastError = "保存历史失败：\(error.localizedDescription)"
        }
        notifyChange()
    }

    func image(for entry: HistoryEntry) throws -> NSImage {
        guard let stored = entries.first(where: { $0.id == entry.id }),
              let image = NSImage(contentsOf: stored.fileURL), image.bitmapCGImage != nil else {
            throw AppError.message("无法读取这张历史图片，文件可能已被移动或损坏。")
        }
        return image
    }

    func delete(_ entry: HistoryEntry) throws {
        guard let stored = entries.first(where: { $0.id == entry.id }) else { return }
        do {
            if fileManager.fileExists(atPath: stored.fileURL.path) {
                try fileManager.removeItem(at: stored.fileURL)
            }
            entries.removeAll { $0.id == stored.id }
            lastError = nil
            notifyChange()
        } catch {
            lastError = "删除历史失败：\(error.localizedDescription)"
            notifyChange()
            throw error
        }
    }

    func clear() throws {
        do {
            // Re-scan to include images added by another store instance.
            entries = try scanEntries()
            for entry in Array(entries) {
                if fileManager.fileExists(atPath: entry.fileURL.path) {
                    try fileManager.removeItem(at: entry.fileURL)
                }
                entries.removeAll { $0.id == entry.id }
            }
            lastError = nil
            notifyChange()
        } catch {
            lastError = "清空历史失败：\(error.localizedDescription)"
            notifyChange()
            throw error
        }
    }

    func refresh() { refresh(notify: true) }

    private func refresh(notify: Bool) {
        do {
            entries = try scanEntries()
            while entries.count > maximumCount, let oldest = entries.last {
                try fileManager.removeItem(at: oldest.fileURL)
                entries.removeLast()
            }
            lastError = nil
        } catch {
            lastError = "读取或整理历史失败：\(error.localizedDescription)"
        }
        if notify { notifyChange() }
    }

    private func scanEntries() throws -> [HistoryEntry] {
        guard fileManager.fileExists(atPath: directoryURL.path) else { return [] }
        let urls = try fileManager.contentsOfDirectory(at: directoryURL,
                                                       includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                       options: [.skipsHiddenFiles])
        return try urls.compactMap { url -> HistoryEntry? in
            guard url.pathExtension.lowercased() == "png" else { return nil }
            let filename = url.deletingPathExtension().lastPathComponent
            guard filename.hasPrefix("snapshot-") else { return nil }
            let suffix = filename.dropFirst("snapshot-".count)
            guard let separator = suffix.firstIndex(of: "-"),
                  let milliseconds = Int64(suffix[..<separator]), milliseconds >= 0,
                  UUID(uuidString: String(suffix[suffix.index(after: separator)...])) != nil else { return nil }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return HistoryEntry(id: url.lastPathComponent,
                                createdAt: Date(timeIntervalSince1970: Double(milliseconds) / 1000), fileURL: url)
        }.sorted {
            if $0.createdAt == $1.createdAt { return $0.id > $1.id }
            return $0.createdAt > $1.createdAt
        }
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }
}
