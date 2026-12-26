// expect-error: stored property 'cache' of 'Sendable'-conforming class 'UserFileRepository' is mutable
//
// `06-repositories.md` §11, §4 rule 6: `@Repository` on a `final class` with a `var` stored property
// and no `@unchecked Sendable`. `Repository` refines `Sendable`, so the conformance the macro adds
// makes the compiler check the stored properties.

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
final class UserFileRepository {
  var cache: [UserFile.ID: UserFile] = [:]
}
