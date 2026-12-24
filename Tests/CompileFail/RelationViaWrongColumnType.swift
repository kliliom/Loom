// expect-error: no exact matches in call to static method 'loadToOne'
//
// `05-relationships.md` §11, §4.4: `@Relation(via: \Self.name) var file: File?` where `name` is a
// `String`. The macro takes the sibling on trust; the generated `loadToOne` call does not type-check.

import Foundation
import Loom

@Table
struct File {
  typealias RawID = Int
  var id: ID
  var path: String
}

@Table
struct Shortcut {
  typealias RawID = Int
  var id: ID
  var name: String
  @Relation(via: \Self.name) var file: File?
}
