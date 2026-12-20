import AppKit
import CloudKit
import Observation
import TootShared
import ToodAnalytics

/// Owns every sticky controller and the shared services. Handles restore,
/// create, remove, show/hide, debounced saving, and the day rollover.
/// `@Observable` so the Home dashboard reflects sticky/task changes live —
/// same source of truth the floating stickies themselves use, nothing
/// duplicated for the dashboard.
@MainActor
@Observable
final class StickyManager {
    private(set) var controllers: [UUID: StickyController] = [:]
    /// Preserves creation order for the status menu / cascading.
    private(set) var order: [UUID] = []
    /// The sticky most recently brought to front or clicked into — what the
    /// global "show active sticky" shortcut jumps to.
    private(set) var mostRecentlyActiveID: UUID?

    @ObservationIgnored private let persistence = PersistenceService()
    let archive = ArchiveService()
    let stickyArchive = StickyArchiveService()
    @ObservationIgnored private var rollover: RolloverScheduler?

    @ObservationIgnored private var saveTimer: Timer?

    init() {
        rollover = RolloverScheduler(onRollover: { [weak self] in await self?.performRollover() ?? false })
    }

    // MARK: - Lifecycle

    func restoreAll() {
        if !persistence.hasSavedFile {
            // True first run: seed a note to type into, but keep it hidden —
            // StickyController's init shows any controller whose model is
            // already isVisible, which used to flash this on screen before
            // onboarding even started. The "Sticky" step is what's supposed
            // to reveal it, via its own explicit bringToFront().
            let model = StickyModel.makeNew(at: cascadeOrigin(), color: .nextNewStickyColor())
            model.isVisible = false
            addController(for: model)
            scheduleSave()
        } else {
            // File exists — respect it even if empty (all stickies deleted).
            for data in persistence.load() {
                let model = StickyModel(data: data)
                addController(for: model)
            }
        }
        rollover?.start()
    }

    private func addController(for model: StickyModel) {
        let controller = StickyController(model: model, manager: self)
        controllers[model.id] = controller
        order.append(model.id)
    }

    // MARK: - Commands

    func newSticky() {
        let origin = cascadeOrigin()
        let model = StickyModel.makeNew(at: origin, color: .nextNewStickyColor())
        addController(for: model)
        controllers[model.id]?.bringToFront()
        scheduleSave()
        Analytics.track(.stickyCreated, ["open_sticky_count": order.count])
    }

    func remove(_ id: UUID) {
        archiveCompletedItems(of: id)
        controllers[id]?.model.detachViewCallbacks()
        controllers[id]?.panel.orderOut(nil)
        controllers[id]?.panel.close()
        controllers[id] = nil
        order.removeAll { $0 == id }
        CloudSyncService.shared.delete(id: id, collection: .sticky)
        UserDefaults.standard.removeObject(forKey: StickyController.fitGrowthKey(for: id))
        scheduleSave()
    }

    /// Sweeps a departing sticky's checked-off items into the item archive,
    /// the same thing the nightly rollover would have done, so closing a
    /// sticky doesn't erase its tasks from today's count and the streak.
    private func archiveCompletedItems(of id: UUID) {
        guard let model = controllers[id]?.model else { return }
        let done = archivedItems(from: model, at: Date())
        guard archive.append(done) else { return }
        for item in done {
            CloudSyncService.shared.save(id: item.id, collection: .archivedItem)
        }
    }

    private func archivedItems(from model: StickyModel, at now: Date) -> [ArchivedItem] {
        model.items.compactMap { item in
            guard item.isDone, !item.text.isEmpty else { return nil }
            return ArchivedItem(
                id: item.id, text: item.text,
                stickyID: model.id, stickyTitle: model.title,
                completedAt: item.completedAt, archivedOn: now,
                stickyColor: model.color)
        }
    }

    /// Snapshots the sticky into `stickyArchive` — a full copy (title,
    /// items, color, day) kept as a browsable memory — then removes it the
    /// same way `remove(_:)` does. The close confirmation is what actually
    /// decides archive vs. delete; this just also keeps a copy.
    func archive(_ id: UUID) {
        guard let model = controllers[id]?.model else { return }
        let archived = ArchivedSticky(id: model.id, data: model.snapshot(), archivedAt: Date())
        stickyArchive.append(archived)
        CloudSyncService.shared.save(id: archived.id, collection: .archivedSticky)
        remove(id)
        Analytics.track(.stickyArchived, ["item_count": archived.data.items.count])
    }

    /// Newest first — same ordering the old archive sheet reloaded with,
    /// kept here so both the Home dashboard's inline archived fan and any
    /// future consumer agree on it without re-deriving it themselves.
    var archivedStickies: [ArchivedSticky] {
        stickyArchive.load().sorted { $0.archivedAt > $1.archivedAt }
    }

    /// Un-archives a memory back into a real, live sticky — the inverse of
    /// `archive(_:)`. Reappears hidden at a fresh cascade position (an
    /// archived sticky's saved frame is stale, possibly off whatever screen
    /// is connected now) rather than popping back exactly where it closed;
    /// the caller (Home's archived fan) brings it to front itself right
    /// after, which shows and focuses it same as opening any other sticky.
    func restoreArchived(_ entry: ArchivedSticky) {
        var data = entry.data
        let origin = cascadeOrigin()
        data.frame = CGRect(x: origin.x, y: origin.y, width: data.frame.width, height: data.frame.height)
        data.isVisible = false
        data.updatedAt = Date()
        let model = StickyModel(data: data)
        addController(for: model)
        stickyArchive.delete(entry.id)
        CloudSyncService.shared.delete(id: entry.id, collection: .archivedSticky)
        CloudSyncService.shared.save(id: model.id, collection: .sticky)
        scheduleSave()
        controllers[model.id]?.bringToFront()
        noteActive(model.id)
        Analytics.track(.archivedStickyRestored)
    }

    /// Removes an archived sticky for good — the inline archived fan's own
    /// "Delete Permanently" action, mirrored from the old archive sheet.
    func deleteArchived(_ id: UUID) {
        stickyArchive.delete(id)
        CloudSyncService.shared.delete(id: id, collection: .archivedSticky)
        Analytics.track(.archivedStickyDeleted)
    }

    /// Reorders the live sticky fan by moving `id` to sit at `index`. Used by
    /// Home's drag-to-reorder; a no-op if `id` isn't currently open.
    func moveSticky(_ id: UUID, to index: Int) {
        guard let from = order.firstIndex(of: id) else { return }
        var updated = order
        updated.remove(at: from)
        let clamped = min(max(0, index), updated.count)
        updated.insert(id, at: clamped)
        // Dropped right back where it started: nothing moved, nothing to count.
        guard updated != order else { return }
        order = updated
        scheduleSave()
        Analytics.track(.stickiesReordered)
    }

    func showAll() { for c in controllers.values { c.show() } }
    func hideAll() { for c in controllers.values { c.hide() } }

    /// Deletes every sticky. Irreversible, same as closing one — the caller
    /// (the status menu) is responsible for confirming with the user first.
    func removeAll() {
        Analytics.track(.allStickiesDeleted, ["count": order.count])
        for id in order { remove(id) }
    }

    func bringToFront(_ id: UUID) {
        controllers[id]?.bringToFront()
        noteActive(id)
    }

    /// Focuses one of the first ten stickies in the same order the status
    /// menu lists them. Returns false when that numbered slot is empty so an
    /// otherwise unrelated Control-number keystroke can continue normally.
    @discardableResult
    func focusSticky(atShortcutIndex index: Int) -> Bool {
        guard (0..<StickySelectionShortcut.maximumStickyCount).contains(index),
              order.indices.contains(index),
              let controller = controllers[order[index]]
        else { return false }
        controller.focusForTyping()
        noteActive(controller.model.id)
        return true
    }

    /// Called by `StickyController` (bringToFront, or the window becoming
    /// key from a plain click) so "show active sticky" always jumps to
    /// whichever one you actually used last.
    func noteActive(_ id: UUID) { mostRecentlyActiveID = id }

    /// The global shortcut: jump to whatever sticky you were last in, or the
    /// most recently created one, or make a brand new one if none exist —
    /// always ends with a sticky on screen, focused and ready to type into.
    func showActiveSticky() {
        NSApp.activate(ignoringOtherApps: true)
        if let id = mostRecentlyActiveID, let c = controllers[id] {
            c.focusForTyping()
        } else if let id = order.last, let c = controllers[id] {
            c.focusForTyping()
        } else {
            newSticky()
        }
    }

    /// (title, id) pairs in creation order for the status menu.
    func stickyList() -> [(title: String, id: UUID)] {
        order.compactMap { id in
            guard let c = controllers[id] else { return nil }
            let title = c.model.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = title.isEmpty ? "To Do" : title
            return (String(label.prefix(30)), id)
        }
    }

    // MARK: - Dashboard stats

    /// All non-empty, unchecked items across every open sticky.
    var unfinishedTaskCount: Int {
        order.reduce(into: 0) { count, id in
            count += controllers[id]?.model.items.filter { !$0.isDone && !$0.text.isEmpty }.count ?? 0
        }
    }

    /// Checked-off today — counts both still-live done items (not yet swept
    /// into the archive by tonight's rollover) and anything already archived
    /// today, so the number is right whichever side of rollover you're on.
    var tasksCompletedToday: Int {
        let cal = Calendar.current
        let liveToday = order.reduce(into: 0) { count, id in
            count += controllers[id]?.model.items.filter {
                $0.isDone && $0.completedAt.map { cal.isDateInToday($0) } == true
            }.count ?? 0
        }
        let archivedToday = archive.load().filter {
            $0.completedAt.map { cal.isDateInToday($0) } == true
        }.count
        return liveToday + archivedToday
    }

    /// Today's completed items with their sticky's color, for the Home
    /// insight card — same "live + archived" merge as `tasksCompletedToday`,
    /// just returning the items themselves instead of a count.
    func completedTodayDisplay() -> [CompletedTaskDisplay] {
        let cal = Calendar.current
        var result: [CompletedTaskDisplay] = []
        for id in order {
            guard let model = controllers[id]?.model else { continue }
            for item in model.items where item.isDone && !item.text.isEmpty {
                guard let completedAt = item.completedAt, cal.isDateInToday(completedAt) else { continue }
                result.append(CompletedTaskDisplay(id: item.id, text: item.text, color: model.color, completedAt: completedAt))
            }
        }
        for archived in archive.load() {
            guard let completedAt = archived.completedAt, cal.isDateInToday(completedAt) else { continue }
            result.append(CompletedTaskDisplay(id: archived.id, text: archived.text, color: archived.stickyColor ?? .pink, completedAt: completedAt))
        }
        return result.sorted { $0.completedAt < $1.completedAt }
    }

    /// A handful of currently open (unchecked, non-empty) items across every
    /// sticky — used by the insight card's zero-state, so a slow day still
    /// has something concrete to show instead of an empty list.
    func openItemsDisplay(limit: Int) -> [OpenTaskDisplay] {
        var result: [OpenTaskDisplay] = []
        for id in order {
            guard let model = controllers[id]?.model else { continue }
            for item in model.items where !item.isDone && !item.text.isEmpty {
                result.append(OpenTaskDisplay(id: item.id, text: item.text))
                if result.count >= limit { return result }
            }
        }
        return result
    }

    // MARK: - Persistence (debounced)

    func scheduleSave() {
        saveTimer?.invalidate()
        let t = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.saveNow() }
        }
        RunLoop.main.add(t, forMode: .common)
        saveTimer = t
    }

    func saveNow() {
        let snapshots = order.compactMap { controllers[$0]?.model.snapshot() }
        persistence.save(snapshots)
        Task { await CloudSyncService.shared.pushLocalChanges() }
    }

    // MARK: - Rollover

    /// Move completed items into the archive; keep unfinished; advance the day.
    ///
    /// Pulls from iCloud first. The rollover stamps every sticky as edited
    /// "now", and it often runs right at launch or wake, before the Mac has
    /// seen anything new. Without the pull, that stamp made the Mac's stale
    /// copies look newest, and they overwrote edits made on the phone.
    ///
    /// Returns false if the archive write failed, so the scheduler leaves
    /// today unstamped and retries at the next trigger.
    private func performRollover() async -> Bool {
        await CloudSyncService.shared.pullRemoteChanges()
        let now = Date()
        var archived: [ArchivedItem] = []
        for id in order {
            guard let model = controllers[id]?.model else { continue }
            archived += archivedItems(from: model, at: now)
        }
        // Archive first, delete second: if the write fails (disk full, sandbox
        // denial) the done items stay on their stickies and the sweep retries.
        guard archive.append(archived) else { return false }
        for id in order {
            guard let model = controllers[id]?.model else { continue }
            model.items.removeDone()
            model.day = now
            model.updatedAt = now
            CloudSyncService.shared.save(id: model.id, collection: .sticky)
        }
        for item in archived {
            CloudSyncService.shared.save(id: item.id, collection: .archivedItem)
        }
        saveNow()
        return true
    }

    // MARK: - Helpers

    /// Tiles new stickies into a grid across the screen — like laying down
    /// cards — starting from whichever corner is set in the status menu.
    /// Columns sit side by side with no overlap; rows fan upward into the
    /// row above, close enough that only each card's title/date/first item
    /// peeks out, but never hiding a whole card.
    private func cascadeOrigin() -> CGPoint {
        guard let screen = NSScreen.main else { return CGPoint(x: 200, y: 200) }
        let visible = screen.visibleFrame
        let cardWidth: CGFloat = 378
        let cardHeight: CGFloat = 490
        let gutter: CGFloat = 24
        let rowStep: CGFloat = 210 // << cardHeight — rows overlap like a fanned stack

        let cols = max(1, Int((visible.width + gutter) / (cardWidth + gutter)))
        let n = order.count
        let colOffset = CGFloat(n % cols) * (cardWidth + gutter)
        let rowOffset = CGFloat(n / cols) * rowStep

        let x: CGFloat
        let y: CGFloat
        switch StickyCorner.startCorner {
        case .topLeft:
            x = visible.minX + gutter + colOffset
            y = visible.maxY - gutter - cardHeight - rowOffset
        case .topRight:
            x = visible.maxX - gutter - cardWidth - colOffset
            y = visible.maxY - gutter - cardHeight - rowOffset
        case .bottomLeft:
            x = visible.minX + gutter + colOffset
            y = visible.minY + gutter + rowOffset
        case .bottomRight:
            x = visible.maxX - gutter - cardWidth - colOffset
            y = visible.minY + gutter + rowOffset
        }
        return CGPoint(x: x, y: y)
    }
}

// MARK: - iCloud sync

extension StickyManager: SyncCollectionSource {
    func record(for id: UUID, zoneID: CKRecordZone.ID) -> CKRecord? {
        controllers[id]?.model.snapshot().toRecord(zoneID: zoneID)
    }

    /// Folds a batch of remotely-changed stickies into the live set. An
    /// existing local sticky only takes the remote copy if it's actually
    /// newer (last-write-wins on `updatedAt`) — and even then, only its
    /// content (title/items/color/font/day), never `frame`/`isVisible`,
    /// which describe this Mac's own window and mean nothing coming from
    /// another device. A sticky with no local match yet is a genuinely new
    /// one from elsewhere — created here too, but hidden (no window frame
    /// from a phone means anything on a Mac desktop) rather than popping
    /// a window on screen unannounced.
    func applyRemoteChanges(_ records: [CKRecord]) {
        for record in records {
            guard let data = StickyData.from(record) else { continue }
            if let existing = controllers[data.id]?.model {
                guard data.updatedAt > existing.updatedAt else { continue }
                existing.title = data.title
                existing.day = data.day
                existing.items = data.items
                existing.colorID = data.colorID
                existing.fontID = data.fontID
                existing.updatedAt = data.updatedAt
            } else {
                let origin = cascadeOrigin()
                var seeded = data
                seeded.frame = CGRect(x: origin.x, y: origin.y, width: 378, height: 490)
                seeded.isVisible = false
                addController(for: StickyModel(data: seeded))
            }
        }
        scheduleSave()
    }

    func applyRemoteDeletions(_ ids: [UUID]) {
        for id in ids where controllers[id] != nil {
            remove(id)
        }
    }
}

/// Which screen corner new stickies tile out from. Set from the status menu.
enum StickyCorner: String, CaseIterable, Identifiable {
    case topLeft, topRight, bottomLeft, bottomRight

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .topLeft:     return "Top Left"
        case .topRight:    return "Top Right"
        case .bottomLeft:  return "Bottom Left"
        case .bottomRight: return "Bottom Right"
        }
    }

    private static let defaultsKey = "today.newStickyCorner"

    static var startCorner: StickyCorner {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(StickyCorner.init) ?? .topLeft }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}
