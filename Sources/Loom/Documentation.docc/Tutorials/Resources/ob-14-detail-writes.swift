import Loom
import SwiftUI

struct FileDetailView: View {
  let id: UserFile.ID
  @Environment(\.loomDatabase) private var database
  @State private var entry: UserFile.Live?
  @State private var isMissing = false

  var body: some View {
    Group {
      if let entry {
        FileDetailContent(entry: entry)
      } else if isMissing {
        Text("No such entry.")
      } else {
        ProgressView()
      }
    }
    .task(id: id) {
      entry = try? await database?.live(UserFile.self, id: id)
      isMissing = entry == nil
    }
  }
}

struct FileDetailContent: View {
  let entry: UserFile.Live
  @State private var failure: String?

  var body: some View {
    Form {
      LabeledContent("Path", value: entry.file?.path ?? "Unknown file")
      LabeledContent("Size", value: "\(entry.size) bytes")
      LabeledContent("Copies", value: "\(entry.count)")
      LabeledContent("Total", value: "\(entry.total) bytes")
      if entry.isDeleted {
        Text("This entry was deleted.")
      } else {
        Button("Add a copy") {
          Task { await addCopy() }
        }
      }
      if let failure {
        Text(failure)
      }
    }
  }

  private func addCopy() async {
    let copies = entry.count + 1
    do {
      _ = try await entry.database.update(entry.id) { $0.count = .set(copies) }
      failure = nil
    } catch {
      failure = String(describing: error)
    }
  }
}
