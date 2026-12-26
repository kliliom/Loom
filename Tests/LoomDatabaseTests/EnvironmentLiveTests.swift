#if canImport(SwiftUI) && (canImport(AppKit) || (canImport(UIKit) && !os(watchOS)))
import Foundation
@_spi(Testing) import LoomCore
import SwiftUI
import Testing

@testable import Loom

/// What `Sx6FileRow` writes to on every evaluation of `body`.
@MainActor
final class Sx6RowProbe {
  struct Shown: Equatable, Sendable {
    var size: Int
    var isDeleted: Bool
  }

  /// One element per evaluation: `nil` while the view has no object.
  private(set) var shown: [Shown?] = []
  /// The object the view held at its last evaluation.
  private(set) var object: UserFile.Live?

  func record(_ live: UserFile.Live?) {
    object = live
    shown.append(live.map { Shown(size: $0.size, isDeleted: $0.isDeleted) })
  }

  /// `true` when the last evaluation of `body` saw exactly this.
  func shows(_ expected: Shown?) -> Bool {
    guard let last = shown.last else { return false }
    return last == expected
  }
}

/// The view of `08-live-objects.md` §6.9, as written there, with a probe: it takes the database from
/// `\.loomDatabase`, asks it for the live object of its row in a `task`, and reads the object in `body`.
struct Sx6FileRow: View {
  @Environment(\.loomDatabase) private var db
  @State private var file: UserFile.Live?
  let id: UserFile.ID
  let probe: Sx6RowProbe

  var body: some View {
    let _ = probe.record(file)
    SwiftUI.Group {
      if let file {
        Text("\(file.size) bytes").opacity(file.isDeleted ? 0.3 : 1)
      } else {
        ProgressView()
      }
    }
    .task(id: id) { file = try? await db?.live(UserFile.self, id: id) }
  }
}

/// The Phase 6 part of the environment value of `10-database-and-configuration.md` (Requirement 10, §6.10): a
/// view reads `\.loomDatabase` and calls `db.live` on it (`08-live-objects.md` §6.9). That the value exists and
/// what it defaults to is in `ConfigurationTests`; `@Fetch` reading it is in `FetchWrapperTests`.
@MainActor
@Suite(.timeLimit(.minutes(2))) struct EnvironmentLiveTests {
  /// The view gets the database the root injected, shows the object `db.live` returned, and is evaluated again
  /// when a commit changes the row and when one deletes it.
  @Test func aViewMakesItsRowLiveThroughTheEnvironmentValue() async throws {
    let db = try await ObsSupport.open()
    let row = try await CtSupport.insertRunningRow(on: db)
    let probe = Sx6RowProbe()
    let host = FwHost(FwRoot(model: FwModel(database: db)) { _ in Sx6FileRow(id: row.id, probe: probe) })
    defer { host.close() }

    // The first evaluation has no object; the task brings it.
    #expect(probe.shown.first == .some(nil))
    await host.wait("the live object") { probe.shows(.init(size: 2048, isDeleted: false)) }
    // It is the object of the injected database: the one any other caller gets for the key.
    let live = try #require(try await db.live(UserFile.self, id: row.id))
    #expect(probe.object === live)
    #expect(probe.object?.database === db)
    #expect(await db.isChangeTrackingInstalled)

    // A commit changes the row: the refresh assigns `value`, and the body that read it is evaluated again.
    _ = try await db.update(UserFile.self, id: row.id) { $0.size = .set(4096) }
    await host.wait("the refreshed size") { probe.shows(.init(size: 4096, isDeleted: false)) }

    // A commit that leaves the row as it is evaluates nothing (`08` §6.5 rule 21).
    await LiveSupport.idle(db)
    await host.idle()
    let evaluations = probe.shown.count
    _ = try await db.insert(User.Draft(name: "bob"))
    _ = try await db.update(UserFile.self, id: row.id) { $0.size = .set(4096) }
    await LiveSupport.idle(db)
    await host.idle()
    #expect(probe.shown.count == evaluations)

    // A commit deletes the row: the view shows the last snapshot as deleted.
    try await db.write { db in
      _ = try await db.from(Attributes.self).delete(allRows: true)
      _ = try await db.delete(UserFile.self, id: row.id)
    }
    await host.wait("the deleted row") { probe.shows(.init(size: 4096, isDeleted: true)) }
    #expect(probe.object === live)
    await db.close()
  }

  /// `\.loomDatabase` defaults to `nil`: without an injected database the view of §6.9 asks nobody, keeps no
  /// object, and no change tracking is installed anywhere.
  @Test func withoutADatabaseInTheEnvironmentTheViewHasNoObject() async throws {
    let db = try await ObsSupport.open()
    let row = try await CtSupport.insertRunningRow(on: db)
    let probe = Sx6RowProbe()
    let host = FwHost(FwRoot(model: FwModel(database: nil)) { _ in Sx6FileRow(id: row.id, probe: probe) })
    defer { host.close() }

    await host.idle()
    #expect(!probe.shown.isEmpty)
    #expect(probe.shown.allSatisfy { $0 == nil })
    #expect(probe.object == nil)
    #expect(await !db.isChangeTrackingInstalled)
    await db.close()
  }
}
#endif
