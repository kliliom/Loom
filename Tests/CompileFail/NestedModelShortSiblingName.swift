// expect-error: cannot find 'Tag' in scope
//
// `01-models-and-macros.md` §11, §6.4: a nested model that names a sibling type by its short name. The
// generated extensions are at file scope, where `Tag` is `Outer.Tag`.

import Foundation
import Loom

enum Outer {
  @Table
  struct Tag {
    typealias RawID = Int
    var id: ID
    var label: String
  }

  @Table
  struct Inner {
    typealias RawID = Int
    var id: ID
    var tagID: Tag.ID
  }
}
