// expect-error: @View requires 'static let definition: ViewDefinition'
//
// `01-models-and-macros.md` §6.6.

import Foundation
import Loom

@View("v_listing")
struct Listing {
  var name: String
}
