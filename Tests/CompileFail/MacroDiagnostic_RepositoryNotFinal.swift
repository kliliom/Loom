// expect-error: @Repository requires 'final' (repositories are Sendable and must not be subclassed)
//
// `06-repositories.md` §4 rule 3, §8.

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
class UserFileRepository {}
