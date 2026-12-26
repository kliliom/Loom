import Loom
import SwiftUI

struct FileListView: View {
  @Fetch(UserFile.all().order(\.size, .desc)) var files

  var body: some View {
    List {
      ForEach(files) { entry in
        NavigationLink(value: entry.id) {
          LabeledContent(entry.file?.path ?? "Unknown file", value: "\(entry.total) bytes")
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
  }
}
