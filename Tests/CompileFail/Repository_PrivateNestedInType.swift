// expect-error: 'Files' is inaccessible due to 'private' protection level
//
// `06-repositories.md` §4 rule 1, `01-models-and-macros.md` §6.4: a `@Repository private struct` nested
// in another type. The `Repository` conformance the macro adds is an extension at file scope and
// cannot name the type. A capability protocol in the inheritance clause changes nothing: the compiler
// still asks the macro for `Repository`. Only a type that states `Repository` itself gets no extension
// and compiles (`Control_Repository.swift`).

import Foundation
import Loom

@Table
struct File {
  typealias RawID = Int
  var id: ID
  var path: String
}

enum Scope {
  @Repository(File.self)
  private struct Files: IdentifiedRepository {}
}
