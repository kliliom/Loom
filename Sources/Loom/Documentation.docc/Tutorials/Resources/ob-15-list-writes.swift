import Foundation
import Loom
import SwiftUI

struct FileListView: View {
  @Fetch(UserFile.all().order(\.size, .desc)) var files
  @Environment(\.loomDatabase) private var database
  @State private var failure: String?

  var body: some View {
    List {
      if let failure {
        Text(failure)
      }
      ForEach(files) { entry in
        NavigationLink(value: entry.id) {
          LabeledContent(entry.file?.path ?? "Unknown file", value: "\(entry.total) bytes")
        }
        .swipeActions {
          Button("Delete", role: .destructive) {
            Task { await delete(entry.id) }
          }
        }
      }
    }
    .overlay {
      switch $files {
      case .loading: ProgressView()
      case .failed(let error): Text(String(describing: error))
      case .loaded: EmptyView()
      }
    }
    .navigationTitle("Files")
    .navigationDestination(for: UserFile.ID.self) { id in
      FileDetailView(id: id)
    }
    .toolbar {
      Button("Add") {
        Task { await add() }
      }
    }
  }

  private func add() async {
    guard let database else { return }
    do {
      try await database.write { db in
        guard let owner = try await db.from(User.self).order(\.id).fetchOne() else { return }
        let file = try await db.insert(File.Draft(path: "/inbox/\(UUID().uuidString).txt"))
        _ = try await db.insert(UserFile.Draft(userID: owner.id, fileID: file.id, size: 1024, count: 1))
      }
      failure = nil
    } catch {
      failure = String(describing: error)
    }
  }

  private func delete(_ id: UserFile.ID) async {
    guard let database else { return }
    do {
      _ = try await UserFileRepository(database: database).delete(id)
      failure = nil
    } catch {
      failure = String(describing: error)
    }
  }
}
