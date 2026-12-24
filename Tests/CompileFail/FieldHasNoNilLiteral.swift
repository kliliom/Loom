// expect-error: 'nil' cannot be assigned to type
//
// `04-writes.md` §11 `fieldHasNoNilLiteral`: `patch.createdAt = nil` must not compile; clearing a
// nullable column is `.set(nil)`.

import Foundation
import Loom

@Table
struct Event {
  typealias RawID = Int
  var id: ID
  var createdAt: Date?
}

func clear() -> Event.Patch {
  var patch = Event.Patch()
  patch.createdAt = nil
  return patch
}
