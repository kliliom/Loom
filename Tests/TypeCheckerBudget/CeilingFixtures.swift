// The 6-term and 8-term `||` predicates of `BudgetFixtures.swift` as single operator chains: the
// form `03-query-dsl.md` §6.5 rule 28 measures and tells callers not to write. This file is not part
// of the failing set. `.bin/type-check-budget` compiles it on its own with
// `-Xfrontend -debug-time-expression-type-checking` and prints the two times (80 to 530 ms and 1.8 to
// 6.9 s when rule 28 was measured). The script finds each chain by the `// ceiling:` line above it.

import Foundation
import Loom

@Table
struct User {
  typealias RawID = Int
  var id: ID
  var name: String
}

@Table
struct File {
  typealias RawID = UUID
  var id: ID
  var path: String
}

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var userID: User.ID
  var fileID: File.ID
  var size: Int
  var count: Int
}

func sixTermChain(db: Database, user: User, file: File) {
  // ceiling: 6
  _ = db.from(UserFile.self).where {
    $0.size < 10 || $0.count < 10 || $0.size == 0 || $0.userID == user.id || $0.fileID == file.id || $0.size > 4096
  }
}

func eightTermChain(db: Database, user: User, file: File) {
  // ceiling: 8
  _ = db.from(UserFile.self).where {
    $0.size < 10 || $0.count < 10 || $0.size == 0 || $0.count == 0 || $0.userID == user.id || $0.fileID == file.id
      || $0.size > 4096 || $0.count > 100
  }
}
