// expect-error: instance method 'lt' requires that 'Kind' conform to 'Comparable'
//
// `03-query-dsl.md` §11, §3.6: `$0.kind.lt(Kind.archived)`, `Kind` a raw-value enum that is
// `Bindable` and not `Comparable`.

import Foundation
import Loom

enum Kind: String, Bindable {
  case active
  case archived
}

@Table
struct Document {
  typealias RawID = Int
  var id: ID
  var kind: Kind
}

func beforeArchived(db: Database) {
  _ = db.from(Document.self).where { $0.kind.lt(Kind.archived) }
}
