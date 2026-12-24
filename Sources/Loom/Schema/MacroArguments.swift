import LoomCore

// The argument types of `@Column` (`01-models-and-macros.md` §3.5). They live outside
// `Macros.swift` so that the library has them wherever the macro declarations are compiled.

/// A column default, the argument of `@Column(default:)`.
///
/// The macro reads the argument as syntax and copies the payload; no `ColumnDefault` value exists
/// at run time (§6.9).
public enum ColumnDefault: Sendable {
  /// A constant of the property's type: a literal (`0`, `-1`, `1.5`, `true`, `"new"`) or a
  /// reference to a constant written with its type (`Status.draft`, `Limits.quota`). It becomes
  /// the default argument of the `Draft` parameter and, rendered with LoomCore's
  /// `asSQLLiteral()`, the column's `DEFAULT` literal.
  case value(any Bindable & Sendable)
  /// A SQL expression, written as a string literal. Trusted SQL from source: rendered as
  /// `DEFAULT (<text>)` in DDL and as `COALESCE(?, <text>)` in `INSERT`.
  case sql(String)
}

/// Foreign-key target override, the argument of `@Column(references:)`.
public enum Reference: Sendable {
  /// Infer from the written type: `X.ID` / `X.ID?` references `X`. The default.
  case inferred
  /// The column is a plain value even if its type is spelled `X.ID`: no constraint, no index,
  /// no `ForeignKeyDescriptor`. A sibling `X?` property is still a to-one relationship
  /// (`02-identifiers.md` §6.9).
  case none
  /// Reference a table that is not a Loom record, or a non-key column. Emits a schema constraint
  /// only; it never takes part in relationship resolution.
  case table(String, column: String)
}
