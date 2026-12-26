// expect-error: referencing instance method 'find' on 'Repository' requires that 'LogLineRepository.Entity' (aka 'LogLine') conform to 'Identified'
//
// `06-repositories.md` §11, §3.3, requirement 2: `find` on a repository whose entity has no key.
// `LogLine` is a table without a primary key: it is a `TableRecord`, so the repository has `insert`,
// and not `Identified`, so it has no `find`.

import Foundation
import Loom

@Table
struct LogLine {
  var message: String
  var at: Double
}

@Repository(LogLine.self)
struct LogLineRepository: WritableRepository {}

func first(in lines: LogLineRepository) async throws {
  _ = try await lines.insert(LogLine.Draft(message: "m", at: 0))
  _ = try await lines.find(1)
}
