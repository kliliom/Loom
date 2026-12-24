// expect-error: 'parent' would store a 'Node' inside 'Node', which a struct cannot do.
//
// `05-relationships.md` §4.4: the macro's diagnostic appears next to the compiler's own.

import Foundation
import Loom

@Table
struct Node {
  typealias RawID = Int
  var id: ID
  var parentID: Node.ID?
  var parent: Node?
}
