// expect-error: cannot infer key path type from context; consider explicitly specifying a root type
//
// `01-models-and-macros.md` §11, `05-relationships.md` §4.3 and §11: `@Relation(via: \.fileID)`
// without a root.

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
  var previousFileID: File.ID?
  @Relation(via: \.fileID) var file: File?
}
