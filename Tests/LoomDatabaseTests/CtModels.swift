// swift-format-ignore-file
//
// Models `ChangeTrackerTests` and `RegionTests` add to the running example (`07-observation.md` §11).

import Foundation
import Loom

/// `07` §6.9 rule 34: a type whose to-many reads its own table. The spec calls it `Node`.
@Table("ct_node")
struct CtNode {
  typealias RawID = Int
  var id: CtNode.ID
  var parentID: CtNode.ID?
  var name: String
  var children: [CtNode]
}

/// A type whose only relationship is a to-one over a nullable key: a row without a key has nothing to follow.
@Table("ct_leaf")
struct CtLeaf {
  typealias RawID = Int
  var id: ID
  var nodeID: CtNode.ID?
  var node: CtNode?
}
