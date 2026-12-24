import Loom
import SwiftUI

// `SwiftUICoexistenceTests` (`01-models-and-macros.md` §11): `@View("…")` in a file that imports
// SwiftUI is the macro; SwiftUI's `View` is a protocol and takes no part in attribute lookup.

@View("v_coexisting")
struct CoexistingRow {
  var name: String
  static let definition: ViewDefinition = .sql(#"SELECT "name" FROM "user""#)
}

struct CoexistingLabel: SwiftUI.View {
  let row: CoexistingRow
  var body: some SwiftUI.View { Text(row.name) }
}

struct CoexistingBareLabel: View {
  var body: some View { Text(CoexistingRow.tableName) }
}
