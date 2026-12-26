// expect-error: value of type 'File.Patch' has no member 'text'
//
// `04-writes.md` §11 `sharedKeyClosureAddressesTheIdsOwner`, §6.14 rule 2: `FileNote.ID` is `File.ID`, so
// the closure of the id-inferring `db.update(note.id) { … }` receives a `File.Patch`. Setting a column
// only `FileNote` has must not compile; `db.update(FileNote.self, id: note.id) { … }` is the form for
// this table.

import Foundation
import Loom

@Table
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String
}

@Table
struct FileNote {
  var id: File.ID
  var text: String
}

func annotate(_ note: FileNote, on db: Database) async throws {
  _ = try await db.update(note.id) { $0.text = .set("x") }
}
