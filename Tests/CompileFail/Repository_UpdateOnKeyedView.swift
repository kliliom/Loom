// expect-error: referencing instance method 'update' on 'Repository' requires that 'FileUsageRepository.Entity' (aka 'FileUsage') conform to 'IdentifiedTableRecord'
//
// `06-repositories.md` §11, §3.5: `update` on a repository of a view with a key. The view is
// `Identified`, so the repository has `find`; the updates are constrained to
// `IdentifiedTableRecord`, because a view cannot be written.

import Foundation
import Loom

@Table
struct File {
  typealias RawID = Int
  var id: ID
  var path: String
}

@Table
struct UserFile {
  typealias RawID = Int
  var id: ID
  var fileID: File.ID
  var size: Int
  var count: Int
}

@View("v_file_usage")
struct FileUsage {
  var id: File.ID
  var totalSize: Int
  static let definition: ViewDefinition = .sql(
    #"SELECT "file_id" AS "id", SUM("size" * "count") AS "total_size" FROM "user_file" GROUP BY "file_id""#
  )
}

@Repository(FileUsage.self)
struct FileUsageRepository: IdentifiedRepository {}

func change(_ usage: FileUsage, in usages: FileUsageRepository) async throws {
  _ = try await usages.find(usage.id)
  _ = try await usages.update(usage)
}
