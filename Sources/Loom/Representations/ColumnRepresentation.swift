import Foundation
import LoomCore

/// A `Bindable` wrapper that stores a Swift value in a different SQL shape.
///
/// `@Column(as: TextDate.self) var createdAt: Date` keeps `Date` in the model, renders the column
/// as `ColumnExpression<TextDate>`, binds `TextDate(createdAt)` and reads `TextDate.column(…).value`.
public protocol ColumnRepresentation: Bindable {
  associatedtype Value: Sendable
  init(_ value: Value)
  var value: Value { get }
}

/// LoomCore's `TextDate` already has `init(_ date: Date)` and `date`.
extension TextDate: ColumnRepresentation {
  public var value: Date { date }
}
