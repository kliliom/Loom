// expect-error: 'via:' must be rooted at 'Revision' (or 'Self').
//
// `05-relationships.md` §4.3 and §4.5 `relation.keyPathRoot`, which carries a fix-it that replaces the root.

import Foundation
import Loom

@Table
struct File {
  typealias RawID = Int
  var id: ID
  var path: String
}

@Table
struct Revision {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  @Relation(via: \File.id) var file: File?
}
