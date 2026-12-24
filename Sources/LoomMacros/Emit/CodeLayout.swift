/// Layout helpers shared by the emitters. The expansions are written as text in the layout the
/// specs show, and the macros turn formatting off, so what is built here is what the compiler
/// and `assertMacroExpansion` see.
enum CodeLayout {
  /// The line width of the project's `.swift-format`.
  static let lineLength = 120

  static func indent(_ lines: [String], by levels: Int = 1) -> [String] {
    let prefix = String(repeating: "  ", count: levels)
    return lines.map { $0.isEmpty ? $0 : prefix + $0 }
  }

  /// `head(a, b) tail` on one line when it fits at `column`, otherwise one item per line:
  ///
  /// ```
  /// head(
  ///   a,
  ///   b
  /// ) tail
  /// ```
  static func call(_ head: String, _ items: [String], tail: String = "", column: Int) -> [String] {
    let oneLine = head + "(" + items.joined(separator: ", ") + ")" + tail
    if column + oneLine.count <= lineLength {
      return [oneLine]
    }
    return multilineCall(head, items, tail: tail)
  }

  static func multilineCall(_ head: String, _ items: [String], tail: String = "") -> [String] {
    var lines = [head + "("]
    for (position, item) in items.enumerated() {
      lines.append("  " + item + (position == items.count - 1 ? "" : ","))
    }
    lines.append(")" + tail)
    return lines
  }

  /// A Swift string literal for text that came from a macro argument: raw when the text holds
  /// a quote or a backslash, which SQL fragments usually do.
  static func literal(_ value: String) -> String {
    value.contains("\"") || value.contains("\\") ? SourceText.rawStringLiteral(value) : SourceText.stringLiteral(value)
  }
}

/// The expressions one column contributes to generated bodies.
struct ColumnCode {
  let column: Column
  /// `true` inside the generated nested types, where `Self` is written as the model's name.
  let nested: Bool

  private func text(_ copied: CopiedText) -> String {
    nested ? copied.nested : copied.text
  }

  /// `try T.column(of: stmt, at: &index)`, converted back from the representation.
  var read: String {
    let base = "try \(text(column.storageType)).column(of: stmt, at: &index)"
    guard column.representation != nil else { return base }
    return base + (column.isOptional ? "?.value" : ".value")
  }

  /// `try T.bind(to: stmt, value: <value>, at: &index)`, converted to the representation.
  /// `forcedOptional` is for a `Draft` member that is optional although the column is not.
  func bind(_ value: String, forcedOptional: Bool = false) -> String {
    let isOptional = column.isOptional || forcedOptional
    let type: String
    let converted: String
    if let representation = column.representation {
      let constructor = text(representation.constructor)
      type = isOptional ? Column.optional(text(representation.type)) : text(representation.type)
      converted = isOptional ? "\(value).map(\(constructor).init)" : "\(constructor)(\(value))"
    } else {
      type = forcedOptional && !column.isOptional ? Column.optional(text(column.type)) : text(column.type)
      converted = value
    }
    return "try \(type).bind(to: stmt, value: \(converted), at: &index)"
  }

  /// The binder of a `Patch` field whose set value is bound to `value`.
  var patchBinder: String {
    guard let representation = column.representation else { return "value.managedBinder" }
    let constructor = text(representation.constructor)
    return column.isOptional ? "value.map(\(constructor).init).managedBinder" : "\(constructor)(value).managedBinder"
  }
}
