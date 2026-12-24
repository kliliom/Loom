// expect-error: argument type 'Usage' does not conform to expected type 'TableRecord'
//
// `02-identifiers.md` §11: a column typed `SomeView.ID` without `references: .none`. The inferred
// foreign key's target is not a `TableRecord`.

import Foundation
import Loom

@View("v_usage")
struct Usage {
  typealias RawID = Int
  var id: ID
  var total: Int
  static let definition: ViewDefinition = .sql(#"SELECT 1 AS "id", 2 AS "total""#)
}

@Table
struct UsageNote {
  typealias RawID = Int
  var id: ID
  var usageID: Usage.ID
  var text: String
}
