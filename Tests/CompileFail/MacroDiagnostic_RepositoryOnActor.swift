// expect-error: repositories must be a final class or a struct; database work already runs on DatabaseActor
//
// `06-repositories.md` §4 rule 4, §8.

import Foundation
import Loom

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var size: Int
  var count: Int
}

@Repository(UserFile.self)
actor UserFileRepository {}
