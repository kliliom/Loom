// expect-error: requires that 'LogLine' conform to 'Identifiable'
//
// `02-identifiers.md` §11 `noKeyGeneratesNoIdentified`: a model without a key is not `Identifiable`.

import Foundation
import Loom

@Table
struct LogLine {
  var message: String
  var at: Double
}

func requireIdentifiable<T: Identifiable>(_: T.Type) {}

func check() {
  requireIdentifiable(LogLine.self)
}
