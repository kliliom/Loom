import Foundation
import Loom

@main
struct CatalogueApp {
  static func main() async throws {
    let db = try await CatalogueDatabase.open()
    let repository = UserFileRepository(database: db)

    let count = try await repository.count()
    let large = try await repository.large(minSize: 1024)
    print("\(count) entries; large: \(large.map { $0.file?.path ?? "?" })")

    await db.close()
  }
}
