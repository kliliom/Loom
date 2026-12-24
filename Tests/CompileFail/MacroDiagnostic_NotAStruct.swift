// expect-error: @Table can only be applied to a struct
//
// `01-models-and-macros.md` §6.6.

import Foundation
import Loom

@Table
final class Account {
  var name: String = ""
}
