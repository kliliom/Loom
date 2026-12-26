import Loom

/// `sql` in normalised form: whitespace runs collapsed to one space, no space after `(` or
/// before `)` and `,`, trimmed. Text inside string literals and quoted identifiers is left
/// alone. LoomCore's `SQLBuilder` joins fragments with single spaces (`( "size" > ? )`), so
/// tests compare rendered SQL through this function.
public func normalizedSQL(_ sql: String) -> String {
  _normalizedSQL(sql)
}
