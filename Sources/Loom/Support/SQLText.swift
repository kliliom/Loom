import LoomCore

/// A token of SQL text, as far as Loom needs to tell them apart.
struct SQLToken {
  enum Kind {
    /// A bare word: a keyword or an unquoted identifier.
    case word
    /// `"…"`, `` `…` `` or `[…]`.
    case quotedIdentifier
    /// `'…'`, or a blob literal `x'…'`.
    case string
    case number
    case leftParenthesis
    case rightParenthesis
    case comma
    case semicolon
    case other
  }

  var kind: Kind
  /// Position in the scalars of the scanned text.
  var range: Range<Int>
}

/// A small tokenizer for SQL text (`09-schema-and-migrations.md` §6.4 rule 26, §6.17 rule 57).
/// It knows quoted identifiers, string literals, comments and parentheses, which is what
/// finding a `DEFAULT` operand, a `CHECK` body or the first keyword of a statement takes.
struct SQLScanner {
  let scalars: [Unicode.Scalar]
  let tokens: [SQLToken]

  init(_ text: String) {
    let scalars = Array(text.unicodeScalars)
    self.scalars = scalars
    self.tokens = Self.tokenize(scalars)
  }

  func text(_ token: SQLToken) -> String { text(token.range) }

  func text(_ range: Range<Int>) -> String {
    String(String.UnicodeScalarView(scalars[range]))
  }

  /// The token's text in upper case when it is a bare word, `nil` otherwise.
  func keyword(_ token: SQLToken) -> String? {
    guard token.kind == .word else { return nil }
    return SQLName.folded(text(token)).uppercased()
  }

  /// The name a token stands for: the text of a bare word, or the content of a quoted
  /// identifier with doubled quotes resolved.
  func identifier(_ token: SQLToken) -> String {
    let raw = text(token)
    guard token.kind == .quotedIdentifier, let first = raw.unicodeScalars.first else { return raw }
    let inner = String(raw.dropFirst().dropLast())
    switch first {
    case "\"": return inner.replacingOccurrences(of: "\"\"", with: "\"")
    case "`": return inner.replacingOccurrences(of: "``", with: "`")
    default: return inner
    }
  }

  /// The index of the `)` that closes the `(` at `open`, or `nil` when there is none.
  func closing(of open: Int) -> Int? {
    var depth = 0
    for index in open..<tokens.count {
      switch tokens[index].kind {
      case .leftParenthesis: depth += 1
      case .rightParenthesis:
        depth -= 1
        if depth == 0 { return index }
      default: break
      }
    }
    return nil
  }

  static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    // The characters SQLite's tokenizer treats as white space, and the byte-order mark.
    scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\u{0C}" || scalar == "\r" || scalar == "\u{FEFF}"
  }

  static func isIdentifierScalar(_ scalar: Unicode.Scalar) -> Bool {
    switch scalar.value {
    case 48...57, 65...90, 97...122: return true
    case 95, 36: return true
    default: return scalar.value >= 0x80
    }
  }

  private static func isDigit(_ scalar: Unicode.Scalar) -> Bool { (48...57).contains(scalar.value) }

  private static func tokenize(_ scalars: [Unicode.Scalar]) -> [SQLToken] {
    var tokens: [SQLToken] = []
    var position = 0
    let count = scalars.count

    func quotedEnd(from start: Int, closing: Unicode.Scalar, doubling: Bool) -> Int {
      var index = start + 1
      while index < count {
        if scalars[index] == closing {
          if doubling, index + 1 < count, scalars[index + 1] == closing {
            index += 2
            continue
          }
          return index + 1
        }
        index += 1
      }
      return count
    }

    while position < count {
      let scalar = scalars[position]
      if isWhitespace(scalar) {
        position += 1
        continue
      }
      if scalar == "-", position + 1 < count, scalars[position + 1] == "-" {
        position += 2
        while position < count, scalars[position] != "\n" { position += 1 }
        continue
      }
      if scalar == "/", position + 1 < count, scalars[position + 1] == "*" {
        position += 2
        while position < count {
          if scalars[position] == "*", position + 1 < count, scalars[position + 1] == "/" {
            position += 2
            break
          }
          position += 1
        }
        continue
      }
      let start = position
      switch scalar {
      case "'":
        position = quotedEnd(from: start, closing: "'", doubling: true)
        tokens.append(SQLToken(kind: .string, range: start..<position))
      case "\"", "`":
        position = quotedEnd(from: start, closing: scalar, doubling: true)
        tokens.append(SQLToken(kind: .quotedIdentifier, range: start..<position))
      case "[":
        position = quotedEnd(from: start, closing: "]", doubling: false)
        tokens.append(SQLToken(kind: .quotedIdentifier, range: start..<position))
      case "(":
        position += 1
        tokens.append(SQLToken(kind: .leftParenthesis, range: start..<position))
      case ")":
        position += 1
        tokens.append(SQLToken(kind: .rightParenthesis, range: start..<position))
      case ",":
        position += 1
        tokens.append(SQLToken(kind: .comma, range: start..<position))
      case ";":
        position += 1
        tokens.append(SQLToken(kind: .semicolon, range: start..<position))
      default:
        let startsNumber =
          isDigit(scalar) || (scalar == "." && position + 1 < count && isDigit(scalars[position + 1]))
        if startsNumber {
          position += 1
          while position < count {
            let next = scalars[position]
            let isSign = next == "+" || next == "-"
            let afterExponent = scalars[position - 1] == "e" || scalars[position - 1] == "E"
            let isHex = position >= start + 2 && (scalars[start + 1] == "x" || scalars[start + 1] == "X")
            if isIdentifierScalar(next) || next == "." || (isSign && afterExponent && !isHex) {
              position += 1
            } else {
              break
            }
          }
          tokens.append(SQLToken(kind: .number, range: start..<position))
        } else if isIdentifierScalar(scalar) {
          position += 1
          while position < count, isIdentifierScalar(scalars[position]) { position += 1 }
          let isBlobPrefix = position - start == 1 && (scalar == "x" || scalar == "X")
          if isBlobPrefix, position < count, scalars[position] == "'" {
            position = quotedEnd(from: position, closing: "'", doubling: true)
            tokens.append(SQLToken(kind: .string, range: start..<position))
          } else {
            tokens.append(SQLToken(kind: .word, range: start..<position))
          }
        } else {
          position += 1
          tokens.append(SQLToken(kind: .other, range: start..<position))
        }
      }
    }
    return tokens
  }
}

enum SQLText {
  /// The normalised form of `00-overview.md` (Conventions 1): whitespace runs collapsed to one
  /// space, no space after `(` or before `)` and `,`, trimmed. Text inside string literals and
  /// quoted identifiers is left alone.
  static func normalized(_ sql: String) -> String {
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

  /// `text` without the parentheses that enclose all of it, as often as `limit` allows.
  static func strippingOuterParentheses(_ text: String, limit: Int = .max) -> String {
    var current = normalized(text)
    var remaining = limit
    while remaining > 0 {
      let scanner = SQLScanner(current)
      guard let first = scanner.tokens.first, first.kind == .leftParenthesis,
        let close = scanner.closing(of: 0), close == scanner.tokens.count - 1,
        scanner.tokens[close].range.upperBound == scanner.scalars.count
      else { break }
      current = normalized(scanner.text(first.range.upperBound..<scanner.tokens[close].range.lowerBound))
      remaining -= 1
    }
    return current
  }

  /// A `DEFAULT` operand or a `CHECK` body in the form two of them are compared in
  /// (`09` §6.4 rule 26): whitespace collapsed, one pair of redundant outer parentheses removed.
  static func normalizedExpression(_ text: String) -> String {
    strippingOuterParentheses(text, limit: 1)
  }

  /// `true` when the first token of `sql` is `BEGIN`, `COMMIT` or `END`, or `ROLLBACK` not
  /// followed directly by `TO` (`09` §6.17 rule 57). Leading white space, comments,
  /// semicolons and a byte-order mark are skipped as SQLite's tokenizer skips them.
  static func isTransactionControl(_ sql: String) -> Bool {
    let scanner = SQLScanner(sql)
    let tokens = scanner.tokens.drop { $0.kind == .semicolon }
    guard let first = tokens.first, let keyword = scanner.keyword(first) else { return false }
    switch keyword {
    case "BEGIN", "COMMIT", "END":
      return true
    case "ROLLBACK":
      guard let second = tokens.dropFirst().first else { return true }
      return scanner.keyword(second) != "TO"
    default:
      return false
    }
  }
}

/// What the stored `CREATE TABLE` text says that no pragma reports (`09` §6.4 rule 26).
struct StoredTableText {
  /// `DEFAULT` operands by folded column name, normalised.
  var defaults: [String: String] = [:]
  /// `CHECK` bodies, normalised, in the order of the text.
  var checks: [String] = []
  var autoincrement = false

  init(createTableSQL sql: String) {
    let scanner = SQLScanner(sql)
    let tokens = scanner.tokens
    guard let open = tokens.firstIndex(where: { $0.kind == .leftParenthesis }),
      let close = scanner.closing(of: open)
    else { return }

    // The definitions between the outer parentheses, split at the commas of depth one.
    var definitions: [Range<Int>] = []
    var start = open + 1
    var depth = 0
    for index in (open + 1)..<close {
      switch tokens[index].kind {
      case .leftParenthesis: depth += 1
      case .rightParenthesis: depth -= 1
      case .comma where depth == 0:
        definitions.append(start..<index)
        start = index + 1
      default: break
      }
    }
    definitions.append(start..<close)

    for definition in definitions where !definition.isEmpty {
      var head = definition.lowerBound
      if scanner.keyword(tokens[head]) == "CONSTRAINT" {
        head += 2
      }
      guard head < definition.upperBound else { continue }
      let isTableConstraint = ["PRIMARY", "UNIQUE", "CHECK", "FOREIGN"].contains(scanner.keyword(tokens[head]) ?? "")
      let column = isTableConstraint ? nil : SQLName.folded(scanner.identifier(tokens[definition.lowerBound]))

      var index = isTableConstraint ? head : definition.lowerBound + 1
      while index < definition.upperBound {
        let token = tokens[index]
        if token.kind == .leftParenthesis {
          index = (scanner.closing(of: index) ?? definition.upperBound - 1) + 1
          continue
        }
        switch scanner.keyword(token) {
        case "CHECK":
          if index + 1 < definition.upperBound, tokens[index + 1].kind == .leftParenthesis,
            let end = scanner.closing(of: index + 1)
          {
            let body = scanner.text(tokens[index + 1].range.upperBound..<tokens[end].range.lowerBound)
            checks.append(SQLText.normalizedExpression(body))
            index = end + 1
            continue
          }
        case "DEFAULT":
          if let column, index + 1 < definition.upperBound {
            let operand = tokens[index + 1]
            var last = index + 1
            if operand.kind == .leftParenthesis {
              last = scanner.closing(of: index + 1) ?? last
            } else if operand.kind == .other, index + 2 < definition.upperBound {
              // A signed number: the sign and the literal.
              last = index + 2
            }
            let text = scanner.text(operand.range.lowerBound..<tokens[last].range.upperBound)
            defaults[column] = SQLText.normalizedExpression(text)
            index = last + 1
            continue
          }
        case "AUTOINCREMENT":
          autoincrement = true
        default:
          break
        }
        index += 1
      }
    }
  }
}

/// What kind of literal a `DEFAULT` text is (`09` §6.15 rule 51).
enum SQLLiteral: Equatable {
  case null
  case boolean
  /// Decimal digits with an optional sign; `inInt64Range` says whether the value fits.
  case integer(inInt64Range: Bool)
  /// A decimal literal with a fraction or an exponent.
  case real
  case hexadecimal
  case string
  case blob

  /// Classifies `text` after removing surrounding white space and any number of enclosing
  /// parentheses. `nil` when it is not a literal: `CURRENT_TIMESTAMP` and every expression.
  init?(_ text: String) {
    let stripped = SQLText.strippingOuterParentheses(text)
    let scanner = SQLScanner(stripped)
    var tokens = scanner.tokens[...]
    var sign: String?
    if let first = tokens.first, first.kind == .other, ["+", "-"].contains(scanner.text(first)) {
      sign = scanner.text(first)
      tokens = tokens.dropFirst()
    }
    guard tokens.count == 1, let token = tokens.first else { return nil }
    let body = scanner.text(token)
    switch token.kind {
    case .number:
      let folded = SQLName.folded(body)
      if folded.hasPrefix("0x") {
        guard folded.count > 2, folded.dropFirst(2).allSatisfy(\.isHexDigit) else { return nil }
        self = .hexadecimal
      } else if folded.allSatisfy({ ("0"..."9").contains($0) }) {
        self = .integer(inInt64Range: Int64((sign == "-" ? "-" : "") + folded) != nil)
      } else {
        guard Self.isDecimal(folded) else { return nil }
        self = .real
      }
    case .string where sign == nil:
      if body.hasPrefix("'") {
        guard body.count >= 2, body.hasSuffix("'") else { return nil }
        self = .string
      } else {
        let digits = body.dropFirst(2).dropLast()
        guard body.hasSuffix("'"), digits.count % 2 == 0, digits.allSatisfy(\.isHexDigit) else { return nil }
        self = .blob
      }
    case .word where sign == nil:
      switch scanner.keyword(token) {
      case "NULL": self = .null
      case "TRUE", "FALSE": self = .boolean
      default: return nil
      }
    default:
      return nil
    }
  }

  /// `digits[.digits][e[±]digits]` or `.digits[e[±]digits]`.
  private static func isDecimal(_ text: String) -> Bool {
    var rest = text[...]
    let whole = rest.prefix(while: { ("0"..."9").contains($0) })
    rest = rest.dropFirst(whole.count)
    var fraction = rest.prefix(0)
    if rest.first == "." {
      rest = rest.dropFirst()
      fraction = rest.prefix(while: { ("0"..."9").contains($0) })
      rest = rest.dropFirst(fraction.count)
    }
    guard !whole.isEmpty || !fraction.isEmpty else { return false }
    if rest.first == "e" {
      rest = rest.dropFirst()
      if rest.first == "+" || rest.first == "-" { rest = rest.dropFirst() }
      let exponent = rest.prefix(while: { ("0"..."9").contains($0) })
      guard !exponent.isEmpty else { return false }
      rest = rest.dropFirst(exponent.count)
    }
    return rest.isEmpty
  }

  /// Whether a column of `storage` in a `STRICT` table takes this literal as its default
  /// (the table of `09` §6.15 rule 51).
  func fits(_ storage: SQLStorageType) -> Bool {
    switch (storage, self) {
    case (_, .null), (.any, _): return true
    case (.integer, .integer(let inRange)): return inRange
    case (.integer, .boolean): return true
    case (.real, .integer), (.real, .real): return true
    case (.text, .string): return true
    case (.blob, .blob): return true
    default: return false
    }
  }
}

/// `sql` in the normalised form of `00-overview.md`; what `LoomTesting.normalizedSQL(_:)` returns.
package func _normalizedSQL(_ sql: String) -> String { SQLText.normalized(sql) }
