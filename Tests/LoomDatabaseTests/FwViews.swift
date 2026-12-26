#if canImport(SwiftUI) && (canImport(AppKit) || (canImport(UIKit) && !os(watchOS)))
import Foundation
import SwiftUI

@testable import Loom

// The views of `FetchWrapperTests`. Each writes what its `body` saw to a probe. Together they are the
// compile-time use of both wrappers in Swift 6 language mode (`07-observation.md` §11).

/// `@Fetch` of `Equatable` rows, declared at the property: the deduplicating initializer (§6.11 rule 43).
struct FwUsersView: View {
  @Fetch(User.all().order(\.id)) var users
  let probe: FwProbe<[String]>

  var body: some View {
    let _ = probe.record(users.map(\.name), $users)
    Text(verbatim: "\(users.count)")
  }
}

/// `@Fetch` of tuple rows, which cannot be compared: the plain initializer.
struct FwPairsView: View {
  @Fetch(User.all().select(\.id, \.name)) var pairs
  let probe: FwProbe<[String]>

  var body: some View {
    let _ = probe.record(pairs.map(\.1), $pairs)
    Text(verbatim: "\(pairs.count)")
  }
}

/// `@Fetch` whose bound value varies: `id:` carries it.
struct FwFilteredUsersView: View {
  @Fetch var users: [User]
  let filter: String
  let probe: FwProbe<[String]>

  init(filter: String, probe: FwProbe<[String]>) {
    _users = Fetch(User.all().where { $0.name.like(filter + "%") }.order(\.id), id: filter)
    self.filter = filter
    self.probe = probe
  }

  var body: some View {
    let _ = probe.record(users.map(\.name), $users, tag: filter)
    Text(verbatim: "\(users.count)")
  }
}

/// `@FetchOne` by primary key.
struct FwUserFileView: View {
  @FetchOne var file: UserFile?
  let probe: FwProbe<Int?>

  init(id: UserFile.ID, probe: FwProbe<Int?>) {
    _file = FetchOne(UserFile.self, id: id)
    self.probe = probe
  }

  var body: some View {
    let _ = probe.record(file?.size, $file)
    Text(verbatim: "\(file?.size ?? -1)")
  }
}

/// `@FetchOne` of a query, in both bindings.
struct FwFirstUserView: View {
  @FetchOne(User.all().order(\.id)) var first
  @FetchOne(User.all().select(\.id, \.name)) var firstPair
  let probe: FwProbe<[String]>

  var body: some View {
    let _ = probe.record([first?.name, firstPair?.1].compactMap { $0 }, $first)
    Text(verbatim: first?.name ?? "")
  }
}
#endif
