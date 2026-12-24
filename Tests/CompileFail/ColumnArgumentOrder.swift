// expect-error: argument 'as' must precede argument 'default'
//
// `01-models-and-macros.md` §11: `@Column(default: …, as: …)` in the wrong order. The attribute is
// type-checked against the macro's declaration before the macro runs.

import Foundation
import Loom

@Table
struct Event {
  typealias RawID = Int
  var id: ID
  @Column(default: .sql("CURRENT_TIMESTAMP"), as: TextDate.self) var createdAt: Date?
}
