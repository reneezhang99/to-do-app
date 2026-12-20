import XCTest
@testable import TootShared

final class TodoItemNestingTests: XCTestCase {
    private func item(_ t: String, nested: Bool = false, done: Bool = false) -> TodoItem {
        TodoItem(text: t, isDone: done, isNested: nested)
    }
    private func show(_ a: [TodoItem]) -> String {
        a.map { ($0.isNested ? "-" : "") + $0.text }.joined(separator: " ")
    }
    private var sample: [TodoItem] {
        [item("A"), item("a1", nested: true), item("B", done: true), item("b1", nested: true), item("C")]
    }

    func testGroupingKeepsChildrenWithParent() {
        XCTAssertEqual(show(sample.groupingDoneAtBottom()), "A -a1 C B -b1")
    }

    func testMovingParentBringsChildren() {
        var a = sample
        XCTAssertTrue(a.moveRow(a[2].id, relativeTo: a[0].id))
        XCTAssertEqual(show(a), "B -b1 A -a1 C")
        var b = sample
        XCTAssertTrue(b.moveRow(b[0].id, relativeTo: b[2].id))
        XCTAssertEqual(show(b), "B -b1 A -a1 C")
    }

    func testMovingRowNeverLandsInsideASubList() {
        var a = sample
        XCTAssertTrue(a.moveRow(a[4].id, relativeTo: a[2].id))
        XCTAssertEqual(show(a), "A -a1 C B -b1")
    }

    func testHiddenParentHidesChildren() {
        let a = sample
        let ids = a.visibleIDs(parentVisible: { !$0.isDone }, childVisible: { !$0.isDone })
        XCTAssertEqual(show(a.filter { ids.contains($0.id) }), "A -a1 C")
    }

    func testDeletingParentPromotesChildren() {
        var a = sample
        a.removeRow(a[0].id)
        XCTAssertEqual(show(a), "a1 B -b1 C")
    }

    func testMergeStyleDeleteKeepsChildrenNested() {
        var a = sample
        a.removeRow(a[2].id, promotingChildren: false)
        XCTAssertEqual(show(a), "A -a1 -b1 C")
    }

    func testDeletingNestedChildLeavesOthersAlone() {
        var a = sample
        a.removeRow(a[1].id)
        XCTAssertEqual(show(a), "A B -b1 C")
    }

    // A finished to-do must stay put and stay visible. If this fails,
    // someone changed the default back to hiding done items — see
    // `ChecklistDefaults.showsDoneItems` for the history before "fixing" it.
    func testDoneItemsStayVisibleInPlaceByDefault() {
        XCTAssertTrue(ChecklistDefaults.showsDoneItems)

        var items = [TodoItem(text: "A"), TodoItem(text: "B"), TodoItem(text: "C")]
        items[1].isDone = true
        let shown = items.visibleIDs(
            parentVisible: { ChecklistDefaults.showsDoneItems || !$0.isDone },
            childVisible: { ChecklistDefaults.showsDoneItems || !$0.isDone }
        )
        XCTAssertEqual(items.filter { shown.contains($0.id) }.map(\.text), ["A", "B", "C"])
    }
}
