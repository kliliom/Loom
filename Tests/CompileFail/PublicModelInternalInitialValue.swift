// expect-error: let 'startingCount' is internal and cannot be referenced from a default argument value
//
// `01-models-and-macros.md` §11, §6.1: a `public` model whose column initial value names an internal
// constant. The value is copied into the default argument of the public memberwise `init`.

import Foundation
import Loom

let startingCount = 10

@Table
public struct Counter {
  public typealias RawID = Int
  public var id: ID
  public var count: Int = startingCount
}
