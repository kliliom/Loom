// expect-error: does not conform to protocol 'Hashable'
//
// `01-models-and-macros.md` §11, §6.5: a model declared `: Hashable` with a column type that is only
// `Equatable`. Loom adds no `Hashable`; the compiler's synthesis fails on the column.

import Foundation
import Loom

struct Weight: Equatable, Sendable, Bindable {
  var grams: Int

  static var defaultSQLStorageType: String { Int.defaultSQLStorageType }

  static func bind(to stmt: borrowing StatementHandle, value: Weight, at index: Int32) throws {
    try Int.bind(to: stmt, value: value.grams, at: index)
  }

  static func column(of stmt: borrowing StatementHandle, at index: Int32) throws -> Weight {
    Weight(grams: try Int.column(of: stmt, at: index))
  }

  func asSQLLiteral() throws -> String { try grams.asSQLLiteral() }
}

@Table
struct Parcel: Hashable {
  typealias RawID = Int
  var id: ID
  var weight: Weight
}
