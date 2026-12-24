/// The naming algorithm of `01-models-and-macros.md` §6.2 and the SQL-name validation that goes with it.
enum Naming {
  /// snake_case with acronym handling: a word starts at a lower→upper boundary and at the last
  /// letter of an upper-case run that is followed by a lower-case letter.
  ///
  /// `UserFile → user_file`, `HTMLSnippet → html_snippet`, `userID → user_id`, `size2x → size2x`.
  /// Nothing is pluralised or singularised.
  static func snakeCase(_ identifier: String) -> String {
    let characters = Array(identifier)
    var result = ""
    result.reserveCapacity(characters.count + 4)
    for (position, character) in characters.enumerated() {
      if position > 0, character.isUppercase {
        let previous = characters[position - 1]
        let next = position + 1 < characters.count ? characters[position + 1] : nil
        if previous.isLowercase || (previous.isUppercase && next?.isLowercase == true) {
          result.append("_")
        }
      }
      result.append(contentsOf: character.lowercased())
    }
    return result
  }

  /// A name Swift wrote with backticks (`` `default` ``) without them.
  static func withoutBackticks(_ identifier: String) -> String {
    guard identifier.count >= 2, identifier.hasPrefix("`"), identifier.hasSuffix("`") else { return identifier }
    return String(identifier.dropFirst().dropLast())
  }

  /// `true` for a name SQLite and Loom accept for a table, a column or an index: not empty, no
  /// NUL byte, and outside the reserved prefixes `sqlite_` and `_loom_`.
  static func isValidSQLName(_ name: String) -> Bool {
    guard !name.isEmpty, !name.unicodeScalars.contains(where: { $0.value == 0 }) else { return false }
    let lowered = name.lowercased()
    return !lowered.hasPrefix("sqlite_") && !lowered.hasPrefix("_loom_")
  }

  /// The label under which a property is passed at a call site. Swift needs no backticks there
  /// and warns about them, except for `inout`, which it cannot read as a label.
  static func argumentLabel(_ identifier: String) -> String {
    let bare = withoutBackticks(identifier)
    return bare == "inout" ? "`inout`" : bare
  }
}
