// expect-error: requires that 'Usage' conform to 'TableRecord'
//
// `01-models-and-macros.md` §4.2, `02-identifiers.md` §4.6: a `@View` is a `ViewRecord`, keyed or not,
// and never a `TableRecord`, so no write API accepts it. (The `db.delete(FileUsage.self, id:)` form of
// `02` §11 `viewIsNotWritable` needs the write methods of a later phase.)

import Foundation
import Loom

@View("v_usage")
struct Usage {
  var id: Int
  var total: Int
  static let definition: ViewDefinition = .sql(#"SELECT 1 AS "id", 2 AS "total""#)
}

func requireTable<T: TableRecord>(_: T.Type) {}

func check() {
  requireTable(Usage.self)
}
