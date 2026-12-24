/// Text the plugin writes into an expansion: quoted SQL identifiers and Swift string literals.
enum SourceText {
  /// A double-quoted SQL identifier with embedded `"` doubled. The same algorithm as LoomCore's
  /// `quotedSQLIdentifier`, which a compiler plugin cannot link.
  static func quotedIdentifier(_ name: String) -> String {
    "\"" + name.replacingAll("\"", with: "\"\"") + "\""
  }

  /// An ordinary Swift string literal: `"user_file"`, `"\"user_id\""`.
  static func stringLiteral(_ value: String) -> String {
    var result = "\""
    for scalar in value.unicodeScalars {
      switch scalar {
      case "\"": result += "\\\""
      case "\\": result += "\\\\"
      case "\n": result += "\\n"
      case "\r": result += "\\r"
      case "\t": result += "\\t"
      case "\0": result += "\\0"
      default:
        if scalar.value < 0x20 || scalar.value == 0x7F {
          result += "\\u{" + String(scalar.value, radix: 16) + "}"
        } else {
          result.unicodeScalars.append(scalar)
        }
      }
    }
    return result + "\""
  }

  /// A raw Swift string literal, `#"…"#`, with as many `#` as the text needs. Text that cannot
  /// stand on one line falls back to an ordinary literal.
  static func rawStringLiteral(_ value: String) -> String {
    if value.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
      return stringLiteral(value)
    }
    var hashes = 1
    var run = 0
    var afterQuoteOrBackslash = false
    for character in value {
      if character == "#", afterQuoteOrBackslash {
        run += 1
        hashes = max(hashes, run + 1)
      } else {
        run = 0
        afterQuoteOrBackslash = character == "\"" || character == "\\"
      }
    }
    let delimiter = String(repeating: "#", count: hashes)
    return delimiter + "\"" + value + "\"" + delimiter
  }

  /// `["a", "b"]`.
  static func stringArrayLiteral(_ values: [String]) -> String {
    "[" + values.map(stringLiteral).joined(separator: ", ") + "]"
  }
}

extension String {
  func replacingAll(_ target: String, with replacement: String) -> String {
    guard !target.isEmpty else { return self }
    var result = ""
    var rest = self[...]
    while let range = rest.firstRange(of: target) {
      result += rest[rest.startIndex..<range.lowerBound]
      result += replacement
      rest = rest[range.upperBound...]
    }
    result += rest
    return result
  }
}
