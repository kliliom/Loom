#if canImport(SwiftUI)
import LoomCore
import SwiftUI

extension EnvironmentValues {
  /// The database SwiftUI views read from through `@Fetch`, `@FetchOne`, and `db.live(...)`.
  /// `nil` until the app provides one; the wrappers stay in `.loading` meanwhile.
  @Entry public var loomDatabase: Database? = nil
}

extension SwiftUI.View {
  /// Injects `database` for `@Fetch`, `@FetchOne`, and view code that reads `\.loomDatabase`.
  /// Accepts `nil`, so a root view can pass a database that is still being opened.
  public func loomDatabase(_ database: Database?) -> some SwiftUI.View {
    environment(\.loomDatabase, database)
  }
}
#endif
