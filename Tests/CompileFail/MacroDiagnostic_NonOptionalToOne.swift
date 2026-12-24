// expect-error: 'file' is a to-one relationship to 'File' (sibling 'fileID' is typed 'File.ID') and must be optional. Declare it as 'File?'.
//
// `05-relationships.md` §4.5 `relation.nonOptionalToOne`, which carries a fix-it that inserts `?`.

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
  var fileID: File.ID
  var file: File
}
