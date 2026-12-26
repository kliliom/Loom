import Loom
import SwiftUI

@main
struct CatalogueApp: App {
  @State private var database: Database?
  @State private var failure: String?

  var body: some Scene {
    WindowGroup {
      NavigationStack {
        if let failure {
          Text(failure)
        } else {
          FileListView()
        }
      }
      .loomDatabase(database)
      .task {
        do {
          database = try await CatalogueDatabase.open()
        } catch {
          failure = String(describing: error)
        }
      }
    }
  }
}
