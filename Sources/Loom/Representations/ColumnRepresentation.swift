import Foundation
import LoomCore

/// A `Bindable` wrapper that stores a Swift value in a different SQL shape.
///
/// `@Column(as: TextDate.self) var createdAt: Date` keeps `Date` in the model, renders the column
/// as `ColumnExpression<TextDate>`, binds `TextDate(createdAt)` and reads `TextDate.column(…).value`.
public protocol ColumnRepresentation: Bindable {
  /// The type the model property has.
  associatedtype Value: Sendable
  /// Wraps a model value for binding.
  init(_ value: Value)
  /// The model value, as the property receives it after a read.
  var value: Value { get }
}

/// LoomCore's `TextDate` already has `init(_ date: Date)` and `date`.
extension TextDate: ColumnRepresentation {
  /// The wrapped date.
  public var value: Date { date }
}
