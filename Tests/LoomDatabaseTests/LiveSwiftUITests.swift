#if canImport(SwiftUI) && (canImport(AppKit) || (canImport(UIKit) && !os(watchOS)))
import Foundation
@_spi(Testing) import LoomCore
import SwiftUI
import Testing

@testable import Loom

/// What the rows of a hosted list wrote at their last evaluation.
@MainActor
final class LtRowProbe {
  private(set) var sizes: [UserFile.ID: Int] = [:]
  private(set) var deleted: Set<UserFile.ID> = []
  private(set) var evaluations: [UserFile.ID: Int] = [:]

  func record(_ file: UserFile.Live) {
    sizes[file.id] = file.size
    if file.isDeleted {
      deleted.insert(file.id)
    } else {
      deleted.remove(file.id)
    }
    evaluations[file.id, default: 0] += 1
  }
}

/// One row: reads the live object in its own `body`, so only this row is evaluated again when it changes.
struct LtFileRow: View {
  let file: UserFile.Live
  let probe: LtRowProbe

  var body: some View {
    probe.record(file)
    return Text("\(file.size) bytes").opacity(file.isDeleted ? 0.3 : 1)
  }
}

/// `Live` is `Identifiable` by its row's key: `ForEach` takes the array without an `id:` argument.
struct LtFileList: View {
  let files: [UserFile.Live]
  let probe: LtRowProbe

  var body: some View {
    VStack {
      ForEach(files) { file in
        LtFileRow(file: file, probe: probe)
      }
    }
  }
}

/// `List` does too.
struct LtFileTable: View {
  let files: [UserFile.Live]

  var body: some View {
    List(files) { file in
      Text("\(file.size)")
    }
  }
}

/// `08-live-objects.md` §11, `LiveSwiftUITests` (§3, §6.9).
@MainActor
@Suite struct LiveSwiftUITests {
  /// `ForEach` over `[UserFile.Live]` compiles without `id:`; hosted, its rows follow the commits.
  @Test func forEachOverLiveObjects() async throws {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    var rows: [UserFile] = []
    for size in 1...3 {
      rows.append(try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: size, count: 1)))
    }
    let files = try await db.live(rows)
    await LiveSupport.idle(db)
    #expect(files.map(\.id) == rows.map(\.id))
    _ = LtFileTable(files: files).body

    let probe = LtRowProbe()
    let host = FwHost(LtFileList(files: files, probe: probe))
    await host.wait("the rows are shown") { probe.sizes.count == 3 }
    #expect(rows.map { probe.sizes[$0.id] } == [1, 2, 3])

    _ = try await db.update(UserFile.self, id: rows[1].id) { $0.size = .set(20) }
    await LiveSupport.idle(db)
    await host.wait("the changed row is shown") { probe.sizes[rows[1].id] == 20 }
    #expect(rows.map { probe.sizes[$0.id] } == [1, 20, 3])

    #expect(try await db.delete(UserFile.self, id: rows[2].id))
    await LiveSupport.idle(db)
    await host.wait("the deleted row is dimmed") { probe.deleted == [rows[2].id] }
    // The last snapshot is still what the row shows.
    #expect(probe.sizes[rows[2].id] == 3)

    // Equal snapshots evaluate no row again (§6.5 rule 21).
    await host.idle()
    let evaluations = probe.evaluations
    await db.notifyChanges(in: UserFile.self)
    await LiveSupport.idle(db)
    await host.idle()
    #expect(probe.evaluations == evaluations)

    host.close()
    await db.close()
  }

  /// `value`, `isDeleted`, `id` and `database` are members of `Live` and win over entity properties of the
  /// same name: an entity with a `value` column is read as `live.value.value`.
  @Test func entityWithAValueColumn() async throws {
    let db = try await ObsSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "/a"))
    let userFile = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 1, count: 1))
    let stored = try await db.insert(Attributes.Draft(userFileID: userFile.id, key: "colour", value: "red"))

    let live: Attributes.Live = try #require(try await db.live(Attributes.self, id: stored.id))
    let snapshot: Attributes = live.value
    #expect(snapshot == stored)
    let column: String = live.value.value
    #expect(column == "red")
    // The other columns are reached through dynamic member lookup.
    #expect(live.key == "colour")
    #expect(live.userFileID == userFile.id)

    _ = try await db.update(Attributes.self, id: stored.id) { $0.value = .set("blue") }
    await LiveSupport.idle(db)
    #expect(live.value.value == "blue")
    _ = Text(live.value.value)
    await db.close()
  }
}
#endif
