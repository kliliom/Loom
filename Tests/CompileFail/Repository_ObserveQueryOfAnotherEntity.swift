// expect-error: no exact matches in call to instance method 'observe'
//
// `06-repositories.md` §11, §3.2: `observe(_:)` given a query over another entity, a `User`
// repository observing a query over `UserFile`. The parameter is `some QueryProtocol<Entity, Row>`, so
// neither overload matches; the compiler names the two entities in a note ("candidate requires that
// the types … 'User' and … 'UserFile' be equivalent"), which the script does not match on.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var size: Int
  var count: Int
}

@Repository(User.self)
struct UserRepository: IdentifiedRepository {}

@Repository(UserFile.self)
struct UserFileRepository: WritableIdentifiedRepository {}

func watch(users: UserRepository, files: UserFileRepository) -> ValueObservation<[UserFile]> {
  users.observe(files.all())
}
