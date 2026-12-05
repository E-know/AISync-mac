import Foundation

struct ChangeComparison {
    struct Line: Identifiable, Equatable {
        let number: Int
        let text: String
        let isChanged: Bool
        var id: Int { number }
    }
    let local: [Line]
    let remote: [Line]

    init(local: String?, remote: String?) {
        let localLines = local?.components(separatedBy: "\n") ?? []
        let remoteLines = remote?.components(separatedBy: "\n") ?? []
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in remoteLines.difference(from: localLines) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        self.local = localLines.enumerated().map { Line(number: $0.offset + 1, text: $0.element, isChanged: removed.contains($0.offset)) }
        self.remote = remoteLines.enumerated().map { Line(number: $0.offset + 1, text: $0.element, isChanged: inserted.contains($0.offset)) }
    }
}
