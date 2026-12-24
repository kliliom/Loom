// expect-error: 'file' is ambiguous: 'fileID' and 'previousFileID' are both typed 'File.ID'.
//
// `05-relationships.md` §4.5 `relation.ambiguousToOne`, which carries one fix-it per candidate.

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
  var file: File?
}
