// expect-error: has no member 'Draft'
//
// `02-identifiers.md` §4.6: a view has no `Draft`, no `Patch` and no write statements.

import Foundation
import Loom

@View("v_usage")
struct Usage {
  var id: Int
  var total: Int
  static let definition: ViewDefinition = .sql(#"SELECT 1 AS "id", 2 AS "total""#)
}

func check() {
  _ = Usage.Draft.self
}
