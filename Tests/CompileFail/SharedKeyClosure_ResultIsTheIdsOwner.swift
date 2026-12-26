// expect-error: cannot convert value of type 'File' to specified type 'FileNote'
//
// `04-writes.md` §11 `sharedKeyClosureAddressesTheIdsOwner`, §6.14 rule 2: `FileNote.ID` is `File.ID`, so
// the id-inferring `db.update(note.id) { … }` builds a `File.Patch` and returns a `File`. Asking it for
// a `FileNote` must not compile; `db.update(FileNote.self, id: note.id) { … }` is the form for this table.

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

func rename(_ note: FileNote, on db: Database) async throws {
  let _: FileNote = try await db.update(note.id) { $0.path = .set("x") }
}
