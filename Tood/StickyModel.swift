import Foundation
import Observation
import TootShared
import ToodAnalytics

/// Runtime model for a single sticky. SwiftUI observes it directly.
/// `StickyData`, the plain `Codable` snapshot this wraps, lives in the
/// TootShared package now — shared with the iOS app — since the
/// Observation macro doesn't encode cleanly and this class's AppKit-focus-
/// bridging design is Mac-specific even where its imports aren't.
@MainActor
@Observable
final class StickyModel: Identifiable {
    let id: UUID
    var title: String
    var day: Date
    var items: [TodoItem]
    var colorID: StickyColor
    var fontID: StickyFont
    var frame: CGRect
    var isVisible: Bool
    /// Bumped by `notifyChanged()`, whatever `onChange?()` used to be called
    /// directly — iCloud sync's last-write-wins conflict resolution needs
    /// this to actually track edits, not just exist as a stored field.
    var updatedAt: Date

    /// Called on any change that should be persisted (routed to the manager).
    @ObservationIgnored var onChange: (() -> Void)?

    /// Mirrors the SwiftUI `@FocusState` so AppKit-level key handling (which
    /// can't see FocusState) knows which row is focused. Not persisted.
    @ObservationIgnored var focusedItemID: UUID?
    @ObservationIgnored var isTitleFocused = false

    /// The height the view may count rows against: the window's height
    /// minus whatever it gained from "grow to fit the real content"
    /// (wrapped rows, a taller title). Counting rows against the raw window
    /// height meant a long wrapped row made the window taller, the count
    /// said "room for another row!", that row made it taller still, and a
    /// collapsed list unrolled itself one row per keystroke.
    ///
    /// One number, set by `StickyController`, on purpose: handing the view
    /// the height and the fit growth separately let it see one change
    /// without the other for a beat, and briefly show a row too many.
    var rowBudgetHeight: CGFloat = 490

    /// Set by the view; invoked by the window's key monitor when backspace is
    /// pressed on an empty/whitespace-only row (SwiftUI's TextField swallows
    /// .delete key presses before onKeyPress ever sees them, even when the
    /// field is empty, so this has to be driven from outside the TextField).
    @ObservationIgnored var onBackspaceEmptyRow: ((UUID) -> Void)?

    /// Set by the view; invoked by the window's key monitor for editing that
    /// crosses TextField boundaries — same reason as `onBackspaceEmptyRow`,
    /// SwiftUI's TextField consumes Return before `onKeyPress` can reliably
    /// inspect the AppKit caret.
    @ObservationIgnored var onSplitTitle: ((Int) -> Void)?
    @ObservationIgnored var onSplitItem: ((UUID, Int) -> Void)?
    @ObservationIgnored var onMergeItemBackward: ((UUID) -> Void)?
    @ObservationIgnored var onMergeItemForward: ((UUID) -> Void)?

    /// Set by the view; invoked by `StickyController.focusForTyping()` (the
    /// global "show active sticky" shortcut) to move keyboard focus onto the
    /// end of the last checklist item — SwiftUI's `@FocusState` isn't
    /// visible from the AppKit-level controller, so this is the same bridge
    /// pattern.
    @ObservationIgnored var onRequestLastItemFocus: (() -> Void)?
    /// Toggles whether completed rows are visible in this sticky. Bridged to
    /// the view so the AppKit key monitor can handle Command-S reliably.
    @ObservationIgnored var onToggleDoneVisibility: (() -> Void)?
    /// Moves the caret to the start of the title (-1) or the end of the
    /// final visible checklist item (+1) for Command-Up/Command-Down.
    @ObservationIgnored var onMoveCaretToDocumentBoundary: ((Int) -> Void)?
    @ObservationIgnored var onMoveCaretHorizontally: ((UUID?, Int) -> Void)?
    @ObservationIgnored var onMoveCaretVertically: ((UUID?, Int, CGFloat) -> Void)?

    /// Set by the view; invoked by the window's key monitor when ⌘V pastes
    /// multi-line text — same bridge pattern, since focusing the resulting
    /// last row needs SwiftUI's `@FocusState`, not visible from here either.
    @ObservationIgnored var onMultilinePaste: (([String], UUID) -> Void)?

    /// Gives the view a chance to stage completion visibility (the particle
    /// burst / staged strikethrough) before the persisted value actually
    /// changes. The Bool is the exact incoming done state.
    @ObservationIgnored var onWillSetDone: ((UUID, Bool) -> Void)?

    init(data: StickyData) {
        self.id = data.id
        self.day = data.day
        self.items = data.items
        self.colorID = data.colorID
        self.fontID = data.fontID
        self.frame = data.frame
        self.isVisible = data.isVisible
        self.updatedAt = data.updatedAt

        // Merge a split-out icon straight back into the title, exactly as
        // if it had never left — see the `emoji` doc comment on StickyData.
        if let emoji = data.emoji, !emoji.isEmpty {
            self.title = "\(emoji) \(data.title)"
        } else {
            self.title = data.title
        }
    }

    var color: StickyColor { colorID }
    var font: StickyFont { fontID }

    func snapshot() -> StickyData {
        StickyData(id: id, title: title, emoji: nil, day: day, items: items,
                   colorID: colorID, fontID: fontID, frame: frame, isVisible: isVisible,
                   updatedAt: updatedAt)
    }

    /// What every mutation below calls instead of `onChange?()` directly —
    /// keeps `updatedAt` actually meaning "last edited" for iCloud sync's
    /// conflict resolution, not just a field that exists but never moves.
    private func notifyChanged() {
        items.untuckFirstRow()
        updatedAt = Date()
        onChange?()
    }

    /// The sticky's view stores closures on this model, and each closure
    /// holds a copy of the view — which holds the model. That loop kept every
    /// closed sticky's model (and all its items) alive for the rest of the
    /// session. Dropping the closures when the sticky closes breaks it.
    func detachViewCallbacks() {
        onBackspaceEmptyRow = nil
        onSplitTitle = nil
        onSplitItem = nil
        onMergeItemBackward = nil
        onMergeItemForward = nil
        onRequestLastItemFocus = nil
        onToggleDoneVisibility = nil
        onMoveCaretToDocumentBoundary = nil
        onMoveCaretHorizontally = nil
        onMoveCaretVertically = nil
        onMultilinePaste = nil
        onWillSetDone = nil
    }

    // MARK: - Ordering
    // Whatever order `items` is actually in — checking a row off no longer
    // moves it; it just strikes through in place. The only thing that
    // changes order is dragging a row (handled directly in
    // StickyRootView's drag gesture, which mutates `items` itself).
    var orderedItems: [TodoItem] { items }

    // MARK: - Mutations (each notifies the manager to persist)

    @discardableResult
    func addItem(after item: TodoItem? = nil) -> UUID {
        // A row made from a tucked-in row starts tucked in too, so a
        // sub-list keeps going until you Shift-Tab out of it.
        let new = TodoItem(isNested: item?.isNested ?? false)
        if let item, let idx = items.firstIndex(where: { $0.id == item.id }) {
            items.insert(new, at: idx + 1)
        } else {
            items.append(new)
        }
        notifyChanged()
        Analytics.track(.itemAdded)
        return new.id
    }

    /// Splits a checklist row at an AppKit UTF-16 caret offset. At column
    /// zero, preserve the existing item intact and insert the blank row before
    /// it; elsewhere the prefix stays in the existing item and the suffix
    /// becomes the following item. Returns the new row to focus.
    @discardableResult
    func splitItem(_ id: UUID, atUTF16Offset offset: Int) -> UUID? {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return nil }
        let text = items[idx].text as NSString
        let split = min(max(offset, 0), text.length)
        let new: TodoItem

        let isNested = items[idx].isNested
        if split == 0 {
            new = TodoItem(isNested: isNested)
            items.insert(new, at: idx)
        } else {
            items[idx].text = text.substring(to: split)
            new = TodoItem(text: text.substring(from: split), isNested: isNested)
            items.insert(new, at: idx + 1)
        }

        notifyChanged()
        Analytics.track(.itemAdded)
        return new.id
    }

    /// Joins the following visible row into `id`, preserving the current row
    /// and returning the UTF-16 offset where the caret should remain.
    @discardableResult
    func mergeItemForward(_ id: UUID, with nextID: UUID) -> Int? {
        guard id != nextID,
              let idx = items.firstIndex(where: { $0.id == id }),
              let nextIndex = items.firstIndex(where: { $0.id == nextID })
        else { return nil }

        let join = (items[idx].text as NSString).length
        items[idx].text += items[nextIndex].text
        items.remove(at: nextIndex)
        notifyChanged()
        return join
    }

    func setText(_ id: UUID, _ text: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        items[idx].text = text
        notifyChanged()
    }

    /// Splits a multi-line paste into one item per line. If the target row
    /// is still empty, the first line fills it and the rest become new
    /// items after it; otherwise the whole paste becomes new items after
    /// the target, leaving what's already typed there alone. Returns the
    /// last inserted item's id, to focus.
    @discardableResult
    func pasteLines(_ lines: [String], after targetID: UUID) -> UUID? {
        guard let idx = items.firstIndex(where: { $0.id == targetID }) else { return nil }
        var remaining = lines
        var insertAt = idx + 1
        if items[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !remaining.isEmpty {
            items[idx].text = remaining.removeFirst()
        }
        var lastID: UUID?
        let isNested = items[idx].isNested
        for line in remaining {
            let newItem = TodoItem(text: line, isNested: isNested)
            items.insert(newItem, at: insertAt)
            insertAt += 1
            lastID = newItem.id
        }
        notifyChanged()
        Analytics.track(.itemAdded, ["via": "paste", "count": lines.count])
        return lastID ?? targetID
    }

    func toggle(_ id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        let isDone = !items[idx].isDone
        setDone(id, isDone: isDone, completedAt: isDone ? Date() : nil)
    }

    /// Broken out from `toggle` so completion undo/redo (which replays a
    /// specific prior state rather than flipping the current one) and the
    /// staged-visibility hook (`onWillSetDone`) both have one place to call.
    func setDone(_ id: UUID, isDone: Bool, completedAt: Date?) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        onWillSetDone?(id, isDone)
        items[idx].isDone = isDone
        items[idx].completedAt = completedAt
        notifyChanged()
    }

    /// Tab tucks a row under the one above it; Shift-Tab pulls it back out.
    /// Just one level, and the very first row can't be tucked because
    /// there's nothing above it to sit under.
    func setNested(_ id: UUID, _ isNested: Bool) {
        guard let idx = items.firstIndex(where: { $0.id == id }),
              items[idx].isNested != isNested,
              !(isNested && idx == 0)
        else { return }
        items[idx].isNested = isNested
        notifyChanged()
        if isNested { Analytics.track(.itemNested) }
    }

    /// Not counted as `item_deleted` here: joining two rows with Backspace
    /// deletes one behind the scenes too. The real delete is counted where
    /// it happens, in `StickyRootView.backspaceDelete`.
    func delete(_ id: UUID, promotingChildren: Bool = true) {
        items.removeRow(id, promotingChildren: promotingChildren)
        notifyChanged()
    }

    /// Applies the reveal-time grouping once, preserving relative order
    /// within the unfinished and completed groups. After this returns,
    /// normal edits and drags are free to change the order again until the
    /// next reveal.
    func groupDoneItemsAtBottom() {
        let grouped = items.groupingDoneAtBottom()
        guard grouped != items else { return }
        items = grouped
        notifyChanged()
    }

    /// Moves one row through the source-of-truth array. Reordering relative
    /// to an item (rather than a visible index) keeps the operation correct
    /// when completed rows are currently hidden from the checklist.
    func moveItem(_ id: UUID, relativeTo targetID: UUID) {
        guard items.moveRow(id, relativeTo: targetID) else { return }
        notifyChanged()
    }


    /// `byUser: false` when the app sets it itself (onboarding painting the
    /// first sticky with the color picked a step earlier), so it isn't
    /// counted as someone changing a sticky's look.
    func setColor(_ c: StickyColor, byUser: Bool = true) {
        colorID = c; notifyChanged()
        if byUser { Analytics.track(.stickyColorChanged, ["color": c.rawValue]) }
    }
    func setFont(_ f: StickyFont, byUser: Bool = true) {
        fontID = f; notifyChanged()
        if byUser { Analytics.track(.stickyFontChanged, ["font": f.rawValue]) }
    }
    func setTitle(_ t: String) { title = t; notifyChanged() }

    // MARK: - Factory

    static func makeNew(
        at origin: CGPoint,
        color: StickyColor = .nextNewStickyColor(),
        font: StickyFont = .defaultFont
    ) -> StickyModel {
        let data = StickyData(
            id: UUID(),
            title: "To Do",
            emoji: nil,
            day: Date(),
            items: [TodoItem()], // start with one empty line, ready to type
            colorID: color,
            fontID: font,
            frame: CGRect(x: origin.x, y: origin.y, width: 378, height: 490),
            isVisible: true
        )
        return StickyModel(data: data)
    }
}
