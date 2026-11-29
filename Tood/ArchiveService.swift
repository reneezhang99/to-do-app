import Foundation
import TootShared

/// Append-only JSON archive alongside the sticky store.
struct ArchiveService {
    private let fileName = "archive.json"

    private var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory,
                                            in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("com.renee.Today", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var fileURL: URL { directory.appendingPathComponent(fileName) }

    func load() -> [ArchivedItem] {
        SavedListFile.load(ArchivedItem.self, from: fileURL)
    }

    /// nil only when the file exists but can't be read at all (an I/O error,
    /// not a decode error) — the one case where writing would replace history
    /// we never saw. A decode failure is handled by `SavedListFile` (copies
    /// the file aside, returns []), which is safe to write over.
    private func loadIfReadable() -> [ArchivedItem]? {
        if FileManager.default.fileExists(atPath: fileURL.path),
           (try? Data(contentsOf: fileURL)) == nil { return nil }
        return load()
    }

    /// Returns whether the items actually reached disk — the rollover uses
    /// this to avoid deleting tasks it couldn't archive.
    @discardableResult
    func append(_ items: [ArchivedItem]) -> Bool {
        guard !items.isEmpty else { return true }
        guard var all = loadIfReadable() else { return false }
        all.append(contentsOf: items)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(all) else { return false }
        do {
            try data.write(to: fileURL, options: .atomic)
            return true
        } catch {
            NSLog("Tood: archive append failed: %@", String(describing: error))
            return false
        }
    }

    var count: Int { load().count }
}
