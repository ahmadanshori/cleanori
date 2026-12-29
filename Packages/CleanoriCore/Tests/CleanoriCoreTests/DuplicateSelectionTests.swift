import Foundation
import Testing
import CleanoriCore

private func copy(_ path: String, lock: LockReason? = nil) -> DuplicateCopy {
    DuplicateCopy(url: URL(filePath: "/h/\(path)"), created: nil, bytes: 10, storageID: path, hasOtherLinks: false, lock: lock)
}

private func ids(_ paths: String...) -> Set<String> { Set(paths.map { "/h/\($0)" }) }

private let three = DuplicateGroup(id: "three", copies: [copy("a"), copy("b"), copy("c")])
private let pair = DuplicateGroup(id: "pair", copies: [copy("x"), copy("y")])
private let withLocked = DuplicateGroup(id: "locked", copies: [copy("p"), copy("Pictures/q", lock: .protectedLocation), copy("r")])

@Test func nothingIsTickedAtFirst() {
    let selection = DuplicateSelection()
    #expect(selection.ids.isEmpty && selection.removals(in: [three, pair]).isEmpty)
}

@Test func lastUntickedCopyCannotBeTicked() {
    var selection = DuplicateSelection()
    selection.toggle(three.copies[0], in: three)
    selection.toggle(three.copies[1], in: three)
    #expect(!selection.canToggle(three.copies[2], in: three))
    selection.toggle(three.copies[2], in: three)
    #expect(selection.ids == ids("a", "b"))
    // A ticked one can always be unticked, and that frees the last one.
    #expect(selection.canToggle(three.copies[0], in: three))
    selection.toggle(three.copies[0], in: three)
    #expect(selection.canToggle(three.copies[2], in: three))
    selection.toggle(three.copies[2], in: three)
    #expect(selection.ids == ids("b", "c"))
}

@Test func lockedCopyIsNeverTickedAndCountsAsTheOneThatStays() {
    var selection = DuplicateSelection()
    #expect(!selection.canToggle(withLocked.copies[1], in: withLocked))
    for copy in withLocked.copies { selection.toggle(copy, in: withLocked) }
    #expect(selection.ids == ids("p", "r"))
}

@Test func allButOldestTicksEveryOtherUnlockedCopy() {
    var selection = DuplicateSelection()
    selection.toggle(three.copies[0], in: three)
    selection.selectAllButOldest(in: [three, pair, withLocked])
    #expect(selection.ids == ids("b", "c", "y", "r"))
    selection.clear()
    #expect(selection.ids.isEmpty)
}

@Test func pruneDropsWhatIsGoneAndNeverLeavesAGroupFullyTicked() {
    var selection = DuplicateSelection()
    selection.selectAllButOldest(in: [three, pair])
    // `a`, the copy that was to stay, is gone: the ticks on the other two may not stand as they are.
    selection.prune(to: [DuplicateGroup(id: "three", copies: [copy("b"), copy("c")])])
    #expect(selection.ids.isEmpty)
    selection.selectAllButOldest(in: [three])
    selection.prune(to: [DuplicateGroup(id: "three", copies: [copy("a"), copy("b"), copy("c", lock: .protectedLocation)])])
    #expect(selection.ids == ids("b"))
}

@Test func removalsCarryOnlyGroupsWithTicks() {
    var selection = DuplicateSelection()
    selection.toggle(three.copies[1], in: three)
    let removals = selection.removals(in: [three, pair])
    #expect(removals == [DuplicateRemoval(group: three, ids: ids("b"))])
    #expect(removals.first?.freedBytes == 10)
}
