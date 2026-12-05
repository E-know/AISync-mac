import Testing
@testable import AISync

struct ChangeComparisonTests {
    @Test
    func testConsecutiveInsertionsKeepShiftedCommonLinesUnchanged() {
        let comparison = ChangeComparison(local: "first\nsecond\nlast", remote: "intro\nfirst\nadded one\nadded two\nsecond\nlast")

        #expect(comparison.local == [
            .init(number: 1, text: "first", isChanged: false),
            .init(number: 2, text: "second", isChanged: false),
            .init(number: 3, text: "last", isChanged: false)
        ])
        #expect(comparison.remote == [
            .init(number: 1, text: "intro", isChanged: true),
            .init(number: 2, text: "first", isChanged: false),
            .init(number: 3, text: "added one", isChanged: true),
            .init(number: 4, text: "added two", isChanged: true),
            .init(number: 5, text: "second", isChanged: false),
            .init(number: 6, text: "last", isChanged: false)
        ])
    }

    @Test
    func testReplacementAndDeletionHighlightOnlyChangedLines() {
        let comparison = ChangeComparison(local: "header\nold value\nremoved\nfooter", remote: "header\nnew value\nfooter")

        #expect(comparison.local == [
            .init(number: 1, text: "header", isChanged: false),
            .init(number: 2, text: "old value", isChanged: true),
            .init(number: 3, text: "removed", isChanged: true),
            .init(number: 4, text: "footer", isChanged: false)
        ])
        #expect(comparison.remote == [
            .init(number: 1, text: "header", isChanged: false),
            .init(number: 2, text: "new value", isChanged: true),
            .init(number: 3, text: "footer", isChanged: false)
        ])
    }

    @Test
    func testEmptyFileIsAnAddedOrRemovedLineComparedWithMissingFile() {
        let added = ChangeComparison(local: nil, remote: "")
        let removed = ChangeComparison(local: "", remote: nil)

        #expect(added.local.isEmpty)
        #expect(added.remote == [.init(number: 1, text: "", isChanged: true)])
        #expect(removed.local == [.init(number: 1, text: "", isChanged: true)])
        #expect(removed.remote.isEmpty)
    }

    @Test
    func testInsertionBetweenRepeatedLinesKeepsBothOccurrencesUnchanged() {
        let comparison = ChangeComparison(local: "header\nrepeat\nrepeat\nfooter", remote: "header\nrepeat\ninserted\nrepeat\nfooter")

        #expect(comparison.local == [
            .init(number: 1, text: "header", isChanged: false),
            .init(number: 2, text: "repeat", isChanged: false),
            .init(number: 3, text: "repeat", isChanged: false),
            .init(number: 4, text: "footer", isChanged: false)
        ])
        #expect(comparison.remote == [
            .init(number: 1, text: "header", isChanged: false),
            .init(number: 2, text: "repeat", isChanged: false),
            .init(number: 3, text: "inserted", isChanged: true),
            .init(number: 4, text: "repeat", isChanged: false),
            .init(number: 5, text: "footer", isChanged: false)
        ])
    }

    @Test
    func testRemovingTrailingNewlineHighlightsThePreservedEmptyLine() {
        let comparison = ChangeComparison(local: "first\nlast\n", remote: "first\nlast")

        #expect(comparison.local == [
            .init(number: 1, text: "first", isChanged: false),
            .init(number: 2, text: "last", isChanged: false),
            .init(number: 3, text: "", isChanged: true)
        ])
        #expect(comparison.remote == [
            .init(number: 1, text: "first", isChanged: false),
            .init(number: 2, text: "last", isChanged: false)
        ])
    }
}
