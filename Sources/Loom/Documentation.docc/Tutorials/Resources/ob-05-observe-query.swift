import Loom

@Repository(UserFile.self)
final class UserFileRepository {
  func large(minSize: Int) async throws -> [UserFile] {
    try await all().where { $0.size >= minSize }.order(\.size, .desc).fetch()
  }

  func observeLarge(minSize: Int) -> ValueObservation<[UserFile]> {
    observe(all().where { $0.size >= minSize }.order(\.size, .desc))
  }
}
