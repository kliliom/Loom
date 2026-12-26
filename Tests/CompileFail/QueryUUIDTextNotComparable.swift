// expect-error: (aka 'UUIDText') conform to 'Comparable'
//
// `01-models-and-macros.md` §11, §3.4: `$0.token < UUIDText(id)` on a `UUIDText` column, in the
// `where` closure of a `Query`. The representation is not `Comparable`.
// `UUIDTextNotComparable.swift` is the same comparison on `Session.columns`.

import Foundation
import Loom

@Table
struct Session {
  typealias RawID = Int
  var id: ID
  @Column(as: UUIDText.self) var token: UUID
}

func olderSessions(db: Database, than id: UUID) {
  _ = db.from(Session.self).where { $0.token < UUIDText(id) }
}
