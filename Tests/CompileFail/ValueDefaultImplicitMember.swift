// expect-error: has no member 'draft'
//
// `01-models-and-macros.md` §11, §6.9: `@Column(default: .value(.draft))`. An implicit member has no
// type at the attribute, so the payload must be written `Status.draft`.

import Foundation
import Loom

enum Status: String, Bindable {
  case draft
  case active
}

@Table
struct Post {
  typealias RawID = Int
  var id: ID
  @Column(default: .value(.draft)) var status: Status
}
