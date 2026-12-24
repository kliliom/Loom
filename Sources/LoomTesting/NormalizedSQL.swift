// `MigrationTesting` (`09-schema-and-migrations.md` §3.4) arrives with Phase 2; Phase 1 ships
// `normalizedSQL(_:)` only.

/// `sql` in the normalised form of `00-overview.md` (Conventions): whitespace runs collapsed to
/// one space, no space after `(` or before `)` and `,`, trimmed. Text inside string literals and
/// quoted identifiers is left alone. Test plans compare rendered SQL through this function.
public func normalizedSQL(_ sql: String) -> String {
  var output = String.UnicodeScalarView()
  var pendingSpace = false
  // The closing delimiter of the string literal or quoted identifier being copied.
  var closing: Unicode.Scalar?

  for scalar in sql.unicodeScalars {
    if let delimiter = closing {
      // A doubled delimiter closes and reopens the run at once; both are copied as they are.
      output.append(scalar)
      if scalar == delimiter {
        closing = nil
      }
      continue
    }
    if scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\r" || scalar == "\u{0C}" {
      pendingSpace = true
      continue
    }
    if pendingSpace {
      pendingSpace = false
      let dropsSpace = scalar == ")" || scalar == "," || output.last == "(" || output.isEmpty
      if !dropsSpace {
        output.append(" ")
      }
    }
    output.append(scalar)
    switch scalar {
    case "'", "\"", "`": closing = scalar
    case "[": closing = "]"
    default: break
    }
  }
  return String(output)
}
