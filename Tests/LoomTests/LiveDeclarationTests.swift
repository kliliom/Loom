import Foundation
import Observation
import Testing

@testable import Loom

/// `LiveDeclarationTests` (`08-live-objects.md` §11, §3.2): the part of `Live` that Phase 1
/// declares. No registry and no change tracking; `init` and `apply` are reached through
/// `@testable import`.
@MainActor
@Suite struct LiveDeclarationTests {
  private func row(size: Int = 1) -> UserFile {
    UserFile(id: UserFile.ID(), userID: 1, fileID: File.ID(), size: size, count: 2)
  }

  /// Counts the `onChange` calls of one `withObservationTracking` registration.
  private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = 0
    var count: Int { lock.withLock { stored } }
    func increment() { lock.withLock { stored += 1 } }
  }

  @Test func liveTypealiasNamesLoomLive() {
    #expect(UserFile.Live.self == Loom.Live<UserFile>.self)
    #expect(FileUsage.Live.self == Loom.Live<FileUsage>.self)
    #expect(Membership.Live.self == Loom.Live<Membership>.self)
  }

  @Test func initStoresValueIDAndDatabase() async throws {
    let db = try await Database.openInMemory()
    let value = row()
    let live = UserFile.Live(value: value, database: db)
    #expect(live.value == value)
    #expect(live.id == value.id)
    #expect(live.database === db)
    #expect(live.isDeleted == false)
  }

  @Test func dynamicMemberReadsThroughValue() async throws {
    let db = try await Database.openInMemory()
    let live = UserFile.Live(value: row(size: 7), database: db)
    #expect(live.size == 7)
    #expect(live.total == 14)
    #expect(live.userID == 1)

    // A tracked read of a dynamic member registers an access to `value`.
    let changes = Counter()
    withObservationTracking {
      _ = live.size
    } onChange: {
      changes.increment()
    }
    var changed = live.value
    changed.size = 8
    live.apply(changed)
    #expect(changes.count == 1)
    #expect(live.size == 8)
  }

  @Test func applyEqualSnapshotNotifiesNobody() async throws {
    let db = try await Database.openInMemory()
    let value = row()
    let live = UserFile.Live(value: value, database: db)
    let changes = Counter()
    withObservationTracking {
      _ = live.value
      _ = live.isDeleted
    } onChange: {
      changes.increment()
    }
    live.apply(value)
    #expect(changes.count == 0)
    #expect(live.value == value)
  }

  @Test func applyDifferentSnapshotAssignsAndNotifiesOnce() async throws {
    let db = try await Database.openInMemory()
    let value = row()
    let live = UserFile.Live(value: value, database: db)
    let changes = Counter()
    withObservationTracking {
      _ = live.value
    } onChange: {
      changes.increment()
    }
    var changed = value
    changed.count = 9
    live.apply(changed)
    #expect(changes.count == 1)
    #expect(live.value == changed)
    #expect(live.id == value.id)
  }

  @Test func applyNilMarksDeletedAndKeepsValueThenRevives() async throws {
    let db = try await Database.openInMemory()
    let value = row()
    let live = UserFile.Live(value: value, database: db)

    let valueChanges = Counter()
    withObservationTracking {
      _ = live.value
    } onChange: {
      valueChanges.increment()
    }
    live.apply(nil)
    #expect(live.isDeleted)
    #expect(live.value == value)
    #expect(valueChanges.count == 0)

    // A second deletion flips nothing and notifies nobody.
    let deletedChanges = Counter()
    withObservationTracking {
      _ = live.isDeleted
    } onChange: {
      deletedChanges.increment()
    }
    live.apply(nil)
    #expect(deletedChanges.count == 0)

    var revived = value
    revived.size = 99
    live.apply(revived)
    #expect(live.isDeleted == false)
    #expect(live.value == revived)
    #expect(deletedChanges.count == 1)
  }

  @Test func liveObjectsAreSendableAndIdentifiableOffTheMainActor() async throws {
    let db = try await Database.openInMemory()
    let lives = [UserFile.Live(value: row(), database: db), UserFile.Live(value: row(), database: db)]
    let ids = Self.ids(of: lives)
    #expect(ids == lives.map(\.value.id))
    #expect(Self.identifiers(of: lives) == ids)
  }

  /// `id` is `nonisolated`, and an array of live objects is `Sendable`.
  private nonisolated static func ids(of lives: [UserFile.Live]) -> [UserFile.ID] {
    let sendable: any Sendable = lives
    _ = sendable
    return lives.map(\.id)
  }

  private nonisolated static func identifiers<T: Identifiable>(of values: [T]) -> [T.ID] {
    values.map(\.id)
  }
}
