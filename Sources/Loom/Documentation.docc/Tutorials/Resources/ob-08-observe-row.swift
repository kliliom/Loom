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

    let watcher = Task {
      for try await files in repository.observeLarge(minSize: 1024) {
        print("Large entries now: \(files.map(\.size))")
      }
      print("The observation ended")
    }

    guard let small = try await repository.all().where({ $0.size < 1024 }).fetchOne() else { return }
    let rowWatcher = Task {
      for try await entry in repository.observe(small.id) {
        print("Entry: \(entry.map { "\($0.size) bytes" } ?? "deleted")")
      }
    }

    try await Task.sleep(for: .milliseconds(100))
    _ = try await repository.update(small.id) { $0.size = .set(2048) }
    try await Task.sleep(for: .milliseconds(100))
    _ = try await repository.delete(small.id)
    try await Task.sleep(for: .milliseconds(100))

    await db.close()
    try await watcher.value
    try await rowWatcher.value
  }
}
