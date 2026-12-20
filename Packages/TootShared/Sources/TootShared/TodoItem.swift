import Foundation

/// A single checklist line. Named `TodoItem` to avoid colliding with Swift's `Task`.
public struct TodoItem: Identifiable, Codable, Equatable {
    public let id: UUID
    public var text: String
    public var isDone: Bool
    /// Set when the item is completed — used for archiving and sort order.
    public var completedAt: Date?
    /// Tucked under the row above it (Tab on the Mac). Only one level deep,
    /// so this is a yes/no, not a depth.
    public var isNested: Bool

    public init(id: UUID = UUID(), text: String = "", isDone: Bool = false, completedAt: Date? = nil,
                isNested: Bool = false) {
        self.id = id
        self.text = text
        self.isDone = isDone
        self.completedAt = completedAt
        self.isNested = isNested
    }

    private enum CodingKeys: String, CodingKey {
        case id, text, isDone, completedAt, isNested
    }

    // Written by hand only so rows saved before nesting existed (no
    // `isNested` key at all) still load, as plain un-nested rows.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        isDone = try c.decode(Bool.self, forKey: .isDone)
        completedAt = try c.decodeIfPresent(Date.self, forKey: .completedAt)
        isNested = try c.decodeIfPresent(Bool.self, forKey: .isNested) ?? false
    }
}

extension Array where Element == TodoItem {
    /// The first row has nothing above it to sit under, so it's never
    /// tucked in. Run after anything that can change which row is first:
    /// deleting, dragging, clearing finished rows.
    public mutating func untuckFirstRow() {
        if first?.isNested == true { self[0].isNested = false }
    }

    /// The rows that travel together: a top-level row plus the tucked-in
    /// rows right under it. Nesting is just a yes/no flag, so a row's
    /// parent is "whichever top-level row sits above it" — which means
    /// anything that moves a parent alone silently hands its children to
    /// a different parent. Moving whole blocks avoids that.
    public func blockRange(containing index: Int) -> Range<Int> {
        var start = index
        while start > 0 && self[start].isNested { start -= 1 }
        var end = index + 1
        while end < count && self[end].isNested { end += 1 }
        return start..<end
    }

    /// Unfinished blocks first, finished blocks last. A block counts as
    /// finished when its parent is — its children ride along, so they stay
    /// under the parent they belong to.
    public func groupingDoneAtBottom() -> [TodoItem] {
        var active: [TodoItem] = []
        var finished: [TodoItem] = []
        var i = 0
        while i < count {
            let block = blockRange(containing: i)
            if self[block.lowerBound].isDone {
                finished += self[block]
            } else {
                active += self[block]
            }
            i = block.upperBound
        }
        return active + finished
    }

    /// Whether a row should show, given a rule for the top-level rows. A
    /// tucked-in row follows its parent: if the parent is hidden, the
    /// children are too (otherwise they'd appear to belong to the row above).
    public func visibleIDs(parentVisible: (TodoItem) -> Bool, childVisible: (TodoItem) -> Bool) -> Set<UUID> {
        var result = Set<UUID>()
        var currentParentVisible = true
        for item in self {
            if item.isNested {
                if currentParentVisible && childVisible(item) { result.insert(item.id) }
            } else {
                currentParentVisible = parentVisible(item)
                if currentParentVisible { result.insert(item.id) }
            }
        }
        return result
    }

    /// Moves a row next to another one. A top-level row brings its
    /// children along and only lands between whole blocks (never in the
    /// middle of someone else's sub-list). A tucked-in row moves alone.
    public mutating func moveRow(_ id: UUID, relativeTo targetID: UUID) -> Bool {
        guard id != targetID,
              let source = firstIndex(where: { $0.id == id }),
              let target = firstIndex(where: { $0.id == targetID })
        else { return false }

        let movesAsBlock = !self[source].isNested
        let range = movesAsBlock ? blockRange(containing: source) : source..<(source + 1)
        guard !range.contains(target) else { return false }

        let moving = Array(self[range])
        let movingDown = target > source
        removeSubrange(range)

        guard let t = firstIndex(where: { $0.id == targetID }) else { return false }
        let insertAt: Int
        if movesAsBlock {
            let targetBlock = blockRange(containing: t)
            insertAt = movingDown ? targetBlock.upperBound : targetBlock.lowerBound
        } else {
            insertAt = movingDown ? t + 1 : t
        }
        insert(contentsOf: moving, at: insertAt)
        return true
    }

    /// Deletes one row. If it was a top-level row with a sub-list, the
    /// children are pulled back out to top level (same rule as
    /// `removeDone`) instead of sliding under whichever row sits above.
    public mutating func removeRow(_ id: UUID, promotingChildren: Bool = true) {
        guard let index = firstIndex(where: { $0.id == id }) else { return }
        if promotingChildren && !self[index].isNested {
            var next = index + 1
            while next < count && self[next].isNested {
                self[next].isNested = false
                next += 1
            }
        }
        remove(at: index)
        untuckFirstRow()
    }

    /// Drops the finished rows. A tucked-in row whose parent was one of
    /// them gets pulled back out, so it doesn't slide under a different row.
    public mutating func removeDone() {
        var parentRemoved = false
        var kept: [TodoItem] = []
        for var item in self {
            if !item.isNested { parentRemoved = item.isDone }
            guard !item.isDone else { continue }
            if item.isNested && parentRemoved { item.isNested = false }
            kept.append(item)
        }
        self = kept
        untuckFirstRow()
    }
}

/// Starting points for how a checklist behaves, kept here (not buried in a
/// view) so a test can stand guard over them.
public enum ChecklistDefaults {
    /// A finished to-do stays right where it is, struck through. It does
    /// NOT disappear and does NOT move.
    ///
    /// This has been "fixed" by hand more than once and kept coming back,
    /// because the opposite was baked in as the default: an August 2026
    /// port added a "hide done items" eye toggle that started out hiding,
    /// and forgot the choice every launch. Hiding is still available from
    /// the eye button, but only as something a person turns on themselves.
    /// Do not flip this without the owner asking for it.
    public static let showsDoneItems = true
}
