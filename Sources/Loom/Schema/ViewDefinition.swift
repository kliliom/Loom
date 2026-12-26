import LoomCore

/// How a view is defined.
public enum ViewDefinition: Sendable {
  /// Raw `SELECT` text (trusted, from source): one statement. Trailing whitespace and a
  /// terminating `;` are ignored; anything else after the `;` is refused with
  /// `LoomORMError.unsupported` when the view is rendered.
  case sql(String)

  /// An unbound query; its `statement().sql` must have no bound parameters.
  case query(any SQLRenderable)
}

extension ViewDefinition {
  /// The text that follows `CREATE VIEW "name" AS` (`09` §6.3 rule 19): a `.sql` definition up
  /// to its first `;` outside string literals, quoted identifiers and comments, with trailing
  /// whitespace removed.
  ///
  /// A `.query` definition renders its `statement()`.
  ///
  /// - Throws: `LoomORMError.unsupported` when anything but whitespace and comments follows
  ///   that `;`, or when the statement of a `.query` definition binds a value.
  func renderedSelect() throws -> String {
    switch self {
    case .sql(let text):
      return try Self.singleStatement(text)
    case .query(let query):
      let statement = query.statement()
      guard statement.binders.isEmpty else {
        throw LoomORMError.unsupported("view definitions cannot bind parameters")
      }
      return statement.sql
    }
  }

  private static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
    // The characters SQLite's tokenizer treats as white space.
    scalar == " " || scalar == "\t" || scalar == "\n" || scalar == "\u{0C}" || scalar == "\r"
  }

  private static func singleStatement(_ text: String) throws -> String {
    let scalars = Array(text.unicodeScalars)
    var position = 0
    var terminator: Int?

    // Advances `position` past a quoted run that starts at `position`; a doubled closing
    // quote stays inside the run.
    func skipQuoted(closing: Unicode.Scalar, doubling: Bool) {
      position += 1
      while position < scalars.count {
        if scalars[position] == closing {
          if doubling, position + 1 < scalars.count, scalars[position + 1] == closing {
            position += 2
            continue
          }
          position += 1
          return
        }
        position += 1
      }
    }

    // Advances `position` past a comment that starts at `position`; `false` when none starts there.
    func skipComment() -> Bool {
      guard position + 1 < scalars.count else { return false }
      if scalars[position] == "-", scalars[position + 1] == "-" {
        position += 2
        while position < scalars.count, scalars[position] != "\n" { position += 1 }
        return true
      }
      if scalars[position] == "/", scalars[position + 1] == "*" {
        position += 2
        while position < scalars.count {
          if scalars[position] == "*", position + 1 < scalars.count, scalars[position + 1] == "/" {
            position += 2
            return true
          }
          position += 1
        }
        return true
      }
      return false
    }

    while position < scalars.count, terminator == nil {
      switch scalars[position] {
      case "'": skipQuoted(closing: "'", doubling: true)
      case "\"": skipQuoted(closing: "\"", doubling: true)
      case "`": skipQuoted(closing: "`", doubling: true)
      case "[": skipQuoted(closing: "]", doubling: false)
      case ";":
        terminator = position
        position += 1
      default:
        if !skipComment() { position += 1 }
      }
    }

    var end = scalars.count
    if let terminator {
      end = terminator
      while position < scalars.count {
        if isWhitespace(scalars[position]) {
          position += 1
        } else if !skipComment() {
          throw LoomORMError.unsupported("view definition must be one SELECT statement")
        }
      }
    }
    while end > 0, isWhitespace(scalars[end - 1]) { end -= 1 }
    return String(String.UnicodeScalarView(scalars[..<end]))
  }
}
