// expect-error: @Repository can only be applied to a final class or a struct
//
// `06-repositories.md` §4 rule 5, §8. The member role reports the diagnostic, and with `-typecheck` the
// compiler expands the members of an enum only when something looks one up: `entityName` does. A
// build reports the error without it.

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
enum UserFileRepository {}

func entityName() -> String {
  "\(UserFileRepository.Entity.self)"
}
