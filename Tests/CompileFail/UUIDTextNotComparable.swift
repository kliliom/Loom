// expect-error: Comparable
//
// `01-models-and-macros.md` §11, §3.4: `$0.token < UUIDText(id)` on a `UUIDText` column. The
// representation is not `Comparable`. Written against `Session.columns`, the value a `where` closure
// receives as `$0` (`Query` is a later phase).

import Foundation
import Loom

@Table
struct Session {
  typealias RawID = Int
  var id: ID
  @Column(as: UUIDText.self) var token: UUID
}

func olderSessions(than id: UUID) -> some LoomCore.Expression {
  Session.columns.token < UUIDText(id)
}
