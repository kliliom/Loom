// swift-format-ignore-file
//
// The models `PatchTests` and `OptimisticLockingTests` add to the running example (`04-writes.md` §11).

import Foundation
import Loom

/// `04` §6.14: a table whose key is another record's id, so `PtFileNote.ID == File.ID`. The spec calls it `FileNote`.
@Table("file_note")
struct PtFileNote {
  var id: File.ID
  var text: String
}

/// `04` §11 `cacheVariantsBounded`: nine patchable columns beside the key, 511 non-empty patch shapes.
@Table("pt_wide")
struct PtWide {
  typealias RawID = Int
  var id: ID
  var c1: Int
  var c2: Int
  var c3: Int
  var c4: Int
  var c5: Int
  var c6: Int
  var c7: Int
  var c8: Int
  var c9: Int
}
