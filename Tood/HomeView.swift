import AppKit
import SwiftUI
import TootShared

/// Shared sizing so the fan layout math and the card itself never drift
/// apart. Narrower/taller than the first pass — closer to the real
/// floating sticky's portrait proportions (378×490-ish) instead of the
/// landscape-ish 200×178 it started as. Not private — Home's inline archived
/// panel reuses these same numbers so its memory cards match exactly.
enum DeskCardMetrics {
    static let width: CGFloat = 178
    static let height: CGFloat = 200
    static let cornerRadius: CGFloat = 5
}

/// The Home screen: greeting + quiet agenda up top, stickies (the real
/// product) fanned out bottom-left, a single pen button for the journal,
/// bottom-right. No chrome at all — settings lives in the status-bar menu
/// (set up once during onboarding), and a new sticky is ⌘N (or the
/// configurable global shortcut) rather than a dedicated button here.
///
/// Reads directly off `StickyManager`/`JournalStore` (the same source of
/// truth the floating stickies and journal itself use), so it updates live.
struct HomeView: View {
    let manager: StickyManager
    let journal: JournalStore

    @State private var showingJournal = false
    @State private var journalInitialDay: Date?
    @State private var locationLabel: String?
    @State private var journalHover = false
    @State private var addCardHover = false
    @State private var showingArchiveSection = false
    @State private var archivedEntries: [ArchivedSticky] = []
    /// Display-only models, built once per reload. Building one inside
    /// `archivedCard` allocated a fresh @Observable model for every card on
    /// every body pass (each hover re-rendered the fan), which churned card
    /// identity and made the hover lift flicker.
    @State private var archivedModels: [UUID: StickyModel] = [:]
    @State private var dropTargetIndex: Int?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let desk = Color(hex: 0xFBF8F1)

    var body: some View {
        ZStack(alignment: .topLeading) {
            // These two paint the full window, including behind the
            // (hidden) title bar. Without ignoresSafeArea they stop short
            // of that region and the window's own white backing shows
            // through as a strip across the top.
            desk.ignoresSafeArea()
            PaperDotsBackground().ignoresSafeArea()

            VStack(alignment: .leading, spacing: 0) {
                announcementBanner
                topRow
                Spacer(minLength: 24)
                bottomRow
            }
            .animation(.easeInOut(duration: 0.25), value: AnnouncementService.shared.current)
            .padding(.horizontal, 44)
            .padding(.top, 30)
            .padding(.bottom, 44)

            // Floats independently of the fan/pill column below so it
            // always stays put in the corner regardless of how tall the
            // fan or the focus pill's row end up being.
            journalButton
                .padding(.horizontal, 44)
                .padding(.bottom, 44)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)

            // Same floating treatment, opposite corner.
            archiveButton
                .padding(.horizontal, 44)
                .padding(.bottom, 44)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

            // The archived fan itself — a dismissible panel that floats
            // in-place above the Archive button rather than a separate
            // sheet/window, so browsing memories never leaves Home.
            archivedPanel
                .padding(.horizontal, 44)
                .padding(.bottom, 96)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        }
        .frame(minWidth: 820, minHeight: 600)
        .sheet(isPresented: $showingJournal) {
            JournalZenView(journal: journal, initialDay: journalInitialDay, onDone: { showingJournal = false })
        }
        .onAppear {
            reloadArchive()
            // Same consent switch the journal stamp honors: turning location
            // off in Settings turns it off everywhere, including this header.
            if AppSettings.shared.journalLocationEnabled {
                LocationStamper.shared.requestLabel { locationLabel = $0 }
            } else {
                locationLabel = nil
            }
        }
        // Archiving a sticky while Home is open shrinks the manager's order,
        // which is the cue the archive just gained an entry.
        .onChange(of: manager.order) { _, _ in reloadArchive() }
    }

    // MARK: - Announcement banner (see AnnouncementService)

    @ViewBuilder
    private var announcementBanner: some View {
        if let announcement = AnnouncementService.shared.current {
            HStack(spacing: 12) {
                Text(announcement.message)
                    .font(.system(size: 13))
                    .foregroundStyle(Color(hex: 0x20211E))
                    .fixedSize(horizontal: false, vertical: true)
                if let urlString = announcement.url, let url = URL(string: urlString) {
                    Link(announcement.linkLabel ?? "Learn more", destination: url)
                        .font(.system(size: 13, weight: .medium))
                }
                Spacer(minLength: 12)
                Button { AnnouncementService.shared.dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color(hex: 0x94F48F).opacity(0.35), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .padding(.bottom, 20)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: - Top: greeting (+ quiet location) and the agenda

    private var topRow: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(greeting)
                    .font(.system(size: 40, weight: .medium))
                Text(dateLine)
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                InsightStatView(manager: manager, journal: journal) { day in
                    journalInitialDay = day
                    showingJournal = true
                }
                .padding(.top, 8)
            }
            Spacer()
            AgendaTimeline()
        }
    }

    /// Quiet, always-there — finished stickies you archived (instead of
    /// deleted) from the close confirmation live here. Floats in the
    /// bottom-left corner, mirroring the journal button's bottom-right spot.
    /// Toggles the inline panel below rather than opening a separate sheet,
    /// so a memory is one click away without ever leaving Home.
    private var archiveButton: some View {
        Button {
            if !showingArchiveSection { reloadArchive() }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                showingArchiveSection.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: showingArchiveSection ? "archivebox.fill" : "archivebox")
                Text("Archive")
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
    }

    /// The inline replacement for the old `ArchivedStickiesView` sheet —
    /// same "browse memories as mini stickies" idea, same
    /// `StickyDeskCard`/`archived_stickies.json` data underneath, just
    /// surfaced in place instead of behind a modal. Capped width/height
    /// (its own horizontal scroll past a handful of entries) so it never
    /// forces Home's window taller regardless of how much is archived.
    @ViewBuilder
    private var archivedPanel: some View {
        if showingArchiveSection {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Archived")
                        .font(.system(size: 14, weight: .medium))
                    Spacer()
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            showingArchiveSection = false
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if archivedEntries.isEmpty {
                    Text("Archive a finished sticky (instead of deleting it) and it'll show up here.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 320, alignment: .leading)
                        .padding(.vertical, 24)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 20) {
                            ForEach(archivedEntries) { entry in
                                archivedCard(entry)
                            }
                        }
                        .padding(.vertical, 6)
                    }
                }
            }
            .padding(20)
            .frame(width: 620)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func archivedCard(_ entry: ArchivedSticky) -> some View {
        // Own throwaway StickyModel purely for display, same trick the old
        // sheet used — StickyDeskCard already renders exactly what a real
        // sticky looks like, so a memory actually looks like one.
        let entryModel = archivedModels[entry.id] ?? StickyModel(data: entry.data)
        return VStack(spacing: 6) {
            StickyDeskCard(model: entryModel, hoverHint: "Restore") {
                restoreArchived(entry)
            }
            Text(Self.archivedDateFormatter.string(from: entry.archivedAt))
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
        .contextMenu {
            Button("Delete Permanently", role: .destructive) {
                requestDeleteArchived(entry)
            }
        }
    }

    private func restoreArchived(_ entry: ArchivedSticky) {
        manager.restoreArchived(entry)
        reloadArchive()
    }

    private func requestDeleteArchived(_ entry: ArchivedSticky) {
        let alert = NSAlert()
        alert.messageText = "Delete this memory for good?"
        let title = entry.data.title.isEmpty ? "To Do" : entry.data.title
        alert.informativeText = "\"\(title)\" will be gone for good, and can't be undone."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        alert.buttons.first?.hasDestructiveAction = true
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        manager.deleteArchived(entry.id)
        reloadArchive()
    }

    private func reloadArchive() {
        archivedEntries = manager.archivedStickies
        archivedModels = Dictionary(archivedEntries.map { ($0.id, StickyModel(data: $0.data)) },
                                    uniquingKeysWith: { first, _ in first })
    }

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let part = hour < 12 ? "morning" : (hour < 18 ? "afternoon" : "evening")
        return "Good \(part), \(Self.firstName)."
    }

    /// "Friday, July 31 · Noe Valley" — quiet, only appears once Location
    /// Services actually resolves something (never blocks or shows an error).
    private var dateLine: String {
        let date = Self.dateFormatter.string(from: Date())
        guard let locationLabel else { return date }
        return "\(date) · \(locationLabel)"
    }

    private static var firstName: String {
        let override = AppSettings.shared.userName
        if !override.isEmpty { return override }
        let full = NSFullUserName()
        return full.split(separator: " ").first.map(String.init) ?? full
    }

    // MARK: - Bottom: stickies, then the focus pill centered underneath
    // (the journal button floats independently, see `body`)

    private var bottomRow: some View {
        VStack(spacing: 14) {
            stickiesFan
            FocusSoundControl()
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    /// No scroll view, no clipping, no fade — the fan just gets denser as
    /// more stickies are added (see `fanPositions`), always fitting the
    /// available width instead of needing to scroll past an edge. That also
    /// means shadows render in full; nothing's there to cut them off.
    ///
    /// "Add another" lives right in the fan itself — one more card slot
    /// (same size/rotation math as a real sticky) rather than a separate
    /// floating button, so it reads as part of the pile instead of a
    /// bolted-on control.
    private var stickiesFan: some View {
        Group {
            if manager.order.isEmpty {
                emptyStickyState
            } else {
                GeometryReader { proxy in
                    ZStack(alignment: .topLeading) {
                        let count = manager.order.count
                        let positions = fanPositions(count: count + 1, availableWidth: proxy.size.width)
                        ForEach(Array(manager.order.enumerated()), id: \.element) { index, id in
                            if let controller = manager.controllers[id] {
                                StickyDeskCard(
                                    model: controller.model,
                                    shortcutLabel: StickySelectionShortcut.keyEquivalent(forStickyIndex: index).map { "⌃\($0)" },
                                    hoverLiftDistance: 24,
                                    isDropTargeted: dropTargetIndex == index
                                ) { manager.bringToFront(id) }
                                    .rotationEffect(.degrees(rotation(for: index)))
                                    .offset(x: positions[index], y: verticalOffset(for: index))
                                    .zIndex(Double(index))
                                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                                    .draggable(id.uuidString)
                                    .dropDestination(for: String.self) { droppedIDs, _ in
                                        guard let sourceIDString = droppedIDs.first,
                                              let sourceID = UUID(uuidString: sourceIDString)
                                        else { return false }
                                        manager.moveSticky(sourceID, to: index)
                                        dropTargetIndex = nil
                                        return true
                                    } isTargeted: { isTargeted in
                                        dropTargetIndex = isTargeted ? index : (dropTargetIndex == index ? nil : dropTargetIndex)
                                    }
                            }
                        }
                        addStickyGhostCard
                            .rotationEffect(.degrees(rotation(for: count))) // same fan math a real inserted sticky would get
                            .offset(x: positions[count], y: verticalOffset(for: count))
                            .zIndex(Double(count))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: DeskCardMetrics.height + 45) // card height + rotation/hover/shadow headroom
        .animation(.spring(response: 0.4, dampingFraction: 0.75), value: manager.order)
    }

    /// The trailing "next slot" in the fan — a thin, warm-toned dotted
    /// outline rather than the fan's own ink color, kept quiet enough that
    /// it never competes with an actual sticky. Hover behavior mirrors
    /// `StickyDeskCard`'s own lift, plus the outline/fill/glyph deepening
    /// a touch — same interaction as a real card, so it reads as one of
    /// them instead of a static placeholder.
    private var addStickyGhostCard: some View {
        // A shaded-down version of the desk's own cream (#FBF8F1), not a
        // neutral grey — mixing toward the ink color rather than just
        // scaling brightness, since cream is close enough to white that a
        // naive darken loses its warmth and reads as grey again.
        let warmGrey = Color(.sRGB, red: 0.659, green: 0.612, blue: 0.510, opacity: 1) // #A89C82
        return Button { manager.newSticky() } label: {
            RoundedRectangle(cornerRadius: DeskCardMetrics.cornerRadius, style: .continuous)
                .strokeBorder(warmGrey.opacity(addCardHover ? 0.85 : 0.65), style: StrokeStyle(lineWidth: 1.3, dash: [4, 3.5]))
                .background(
                    RoundedRectangle(cornerRadius: DeskCardMetrics.cornerRadius, style: .continuous)
                        .fill(warmGrey.opacity(addCardHover ? 0.09 : 0.05))
                )
                .frame(width: DeskCardMetrics.width, height: DeskCardMetrics.height)
                .overlay(
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .light))
                        .foregroundStyle(warmGrey.opacity(addCardHover ? 0.9 : 0.75))
                )
                .offset(y: addCardHover ? -9 : 0)
        }
        .buttonStyle(.plain)
        .onHover { addCardHover = $0 }
        .animation(.easeInOut(duration: 0.15), value: addCardHover)
        .help("New sticky")
    }

    /// Zero stickies — a real sticky (same paper/title look as
    /// `StickyDeskCard`, in whatever the default color is), not a generic
    /// dashed placeholder, with its own invitation to create the first one.
    private var emptyStickyState: some View {
        let color = StickyColor.defaultColor ?? .pink
        return Button { manager.newSticky() } label: {
            VStack(alignment: .leading, spacing: 12) {
                Text("To Do")
                    .font(.custom("HelveticaNeue", size: 17))
                    .foregroundStyle(color.titleInk)
                    .lineLimit(1)

                HStack(spacing: 8) {
                    Image(systemName: "plus.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(color.ink.opacity(0.6))
                    Text("Create your first")
                        .font(.system(size: 12.5))
                        .foregroundStyle(color.ink.opacity(0.7))
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .frame(width: DeskCardMetrics.width, height: DeskCardMetrics.height, alignment: .topLeading)
            .background(color.paper, in: RoundedRectangle(cornerRadius: DeskCardMetrics.cornerRadius, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 13, y: 8)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Left-to-right x offsets for each card. Starts at a comfortable,
    /// mostly-unoverlapped spacing and each gap decays geometrically — fanned
    /// out on the left, progressively closer/"stuck together" toward the
    /// right. If that natural sequence would still run past the available
    /// width (many stickies), the whole sequence is scaled down uniformly so
    /// everything fits — cards compress into a tighter stack rather than
    /// ever needing to scroll.
    private func fanPositions(count: Int, availableWidth: CGFloat) -> [CGFloat] {
        guard count > 0 else { return [] }
        let cardWidth = DeskCardMetrics.width
        let baseStep: CGFloat = 105
        let decay: CGFloat = 0.8

        let deltas: [CGFloat] = (0..<(count - 1)).map { i in
            baseStep * CGFloat(pow(Double(decay), Double(i)))
        }
        let rawSpan = deltas.reduce(0, +)
        let maxSpan = max(0, availableWidth - cardWidth)
        let scale = (rawSpan > maxSpan && rawSpan > 0) ? maxSpan / rawSpan : 1

        var positions: [CGFloat] = [0]
        var x: CGFloat = 0
        for delta in deltas {
            x += delta * scale
            positions.append(x)
        }
        return positions
    }

    private func rotation(for index: Int) -> Double {
        [-3, 1.5, -1.5, 2.5, -2][index % 5]
    }

    private func verticalOffset(for index: Int) -> Double {
        [8, 16, 4, 12, 6][index % 5] // modest stagger
    }

    private var journalButton: some View {
        HStack(spacing: 12) {
            Text("Add journal entry")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .opacity(journalHover ? 1 : 0)
                .offset(x: journalHover ? 0 : 4)

            Button { journalInitialDay = nil; showingJournal = true } label: {
                Text("✎")
                    .font(.custom("ABCStefanTrial-Simple", size: 20))
                    .foregroundStyle(desk)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(Color(hex: 0x20211E)))
                    .scaleEffect(journalHover ? 1.07 : 1)
            }
            .buttonStyle(.plain)
        }
        .onHover { journalHover = $0 }
        .animation(.easeInOut(duration: 0.15), value: journalHover)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE, MMMM d"
        return f
    }()

    private static let archivedDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, yyyy"
        return f
    }()
}

/// One sticky on the desk — same paper color/type as the real sticky, sized
/// up to be the clear focal point, with a hover hint that appears when
/// hovering its corner specifically (not the whole card). Defaults to "Pop
/// out", foreshadowing the floating window it becomes when clicked — but
/// Home's inline archived panel reuses this exact card for its memories,
/// passing "Restore" instead, hence the override.
struct StickyDeskCard: View {
    let model: StickyModel
    var hoverHint: String = "Pop out"
    /// Shown as a small badge above the card on hover — the live fan on Home
    /// passes its Control-number shortcut (e.g. "⌃1"); the archived fan and
    /// the empty-state card leave it nil.
    var shortcutLabel: String? = nil
    /// How far the card lifts on hover. Home's live fan passes a more
    /// dramatic 24pt (it's the thing you're actually working the whole
    /// dashboard around); the archived fan keeps the original, quieter 9pt.
    var hoverLiftDistance: CGFloat = 9
    /// True while another card is being dragged over this one — draws an
    /// accent ring so a reorder drop target is unambiguous.
    var isDropTargeted: Bool = false
    var onShow: () -> Void

    @State private var hovering = false
    @State private var hoveringCorner = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Reduce Motion still gets the shadow deepening (no actual movement)
    /// but skips the scale/lift itself.
    private var lifting: Bool { hovering && !reduceMotion }

    var body: some View {
        Button(action: onShow) {
            ZStack(alignment: .topTrailing) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.title.isEmpty ? "To Do" : model.title)
                        .font(.custom("HelveticaNeue", size: 17))
                        .foregroundStyle(model.color.titleInk)
                        .lineLimit(1)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(model.items.prefix(3)) { item in
                            HStack(spacing: 8) {
                                // Same shape/values as the real sticky's checkbox
                                // (StickyRootView.checkbox), just not interactive here.
                                ZStack {
                                    if item.isDone {
                                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                                            .fill(model.color.ink.opacity(0.3))
                                            .frame(width: 11, height: 11)
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 7, weight: .bold))
                                            .foregroundStyle(model.color.paper)
                                    } else {
                                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                                            .stroke(model.color.ink.opacity(0.3), lineWidth: 1.1)
                                            .frame(width: 11, height: 11)
                                    }
                                }
                                .frame(width: 11, height: 11)
                                Text(item.text.isEmpty ? " " : item.text)
                                    .font(model.font.body(12.5))
                                    .foregroundStyle(item.isDone ? model.color.inkSecondary : model.color.ink.opacity(0.8))
                                    .strikethrough(item.isDone, color: model.color.inkSecondary)
                                    .lineLimit(1)
                            }
                            // Tucked-in rows line up under the text above
                            // (11pt box + 8pt gap), same as on the sticky.
                            .padding(.leading, item.isNested ? 19 : 0)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(18)
                .frame(width: DeskCardMetrics.width, height: DeskCardMetrics.height, alignment: .topLeading)
                .background(model.color.paper, in: RoundedRectangle(cornerRadius: DeskCardMetrics.cornerRadius, style: .continuous))
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: DeskCardMetrics.cornerRadius, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    }
                }
                .shadow(color: .black.opacity(hovering ? 0.28 : 0.2), radius: hovering ? 20 : 13, y: hovering ? 12 : 8)
                .scaleEffect(lifting ? 1.02 : 1)
                .offset(y: lifting ? -hoverLiftDistance : 0)

                if hoveringCorner {
                    Text(hoverHint)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.8), in: Capsule())
                        .foregroundStyle(.white)
                        .offset(x: -10, y: 10)
                        .transition(.opacity)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .overlay(alignment: .topTrailing) {
            // A dedicated hover target just for the corner, matching the
            // request that "Pop out" only appears there, not the whole card.
            Color.clear
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
                .onHover { hoveringCorner = $0 }
                .offset(y: lifting ? -hoverLiftDistance : 0)
        }
        .overlay(alignment: .topLeading) {
            if let shortcutLabel, hovering {
                Text(shortcutLabel)
                    .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.black.opacity(0.75), in: Capsule())
                    .foregroundStyle(.white)
                    .offset(x: -4, y: lifting ? -hoverLiftDistance - 10 : -10)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: hovering)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isDropTargeted)
    }
}
