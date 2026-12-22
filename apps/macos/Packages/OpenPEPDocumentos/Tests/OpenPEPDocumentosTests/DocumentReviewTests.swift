// SPDX-FileCopyrightText: 2026 Carlos Pedrotti and OpenPEP contributors <https://github.com/openpep/openpep>
// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import OpenPEPDocumentos
import Testing

@Suite struct DocumentReviewTests {
    func item(_ id: String, _ state: ReviewDocument.State = .open) -> ReviewDocument { ReviewDocument(id: id, title: id, summary: "", state: state) }
    @Test func theNextPendingDocumentOpensAndOnlyArchivedOnesAreDelivered() {
        var list = [item("a"), item("b", .signed(number: nil)), item("c", .kept), item("d", .unsaved)]
        #expect(list.pending(after: "a")?.id == "d" && list.pending(after: "d")?.id == "a")
        #expect(list.deliverable.map(\.id) == ["b", "c"] && !list.isComplete)
        list[1].hasFile = false
        #expect(list.deliverable.map(\.id) == ["c"])
        list[0].state = .kept; list[3].state = .signed(number: "1")
        #expect(list.isComplete && list.pending(after: "a") == nil)
        #expect(![ReviewDocument]().isComplete)
    }
    @MainActor @Test func copiesHaveReadableNamesOfTheirOwn() throws {
        let files = try ReviewDelivery.copies([("Receita: a/b", Data("1".utf8)), ("Receita: a/b", Data("2".utf8))], prefix: "openpep-teste-")
        defer { try? FileManager.default.removeItem(at: files[0].deletingLastPathComponent()) }
        #expect(files.map(\.lastPathComponent) == ["Receita- a-b.pdf", "Receita- a-b 2.pdf"])
        #expect(try files.map { try Data(contentsOf: $0) } == [Data("1".utf8), Data("2".utf8)])
        #expect(ReviewDelivery.combined([Data("x".utf8)]) == nil && ReviewDelivery.combined([]) == nil)
    }
}
