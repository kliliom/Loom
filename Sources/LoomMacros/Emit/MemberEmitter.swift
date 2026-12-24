/// Emits the members `@Table` and `@View` add to the struct body: the `ID` and `Live` aliases or
/// the composite `ID`, the memberwise `init`, `Columns`, and for a table `Draft` and `Patch`
/// (`01-models-and-macros.md` §4, `02-identifiers.md` §4, `04-writes.md` §4.1 and §4.2).
///
/// Every string is one declaration, written without base indentation.
struct MemberEmitter {
  let model: ModelDeclaration

  private var access: String { model.access }
  private static let binderType = "LoomCore.Database.ManagedBinder"

  func members() -> [String] {
    var result: [String] = []
    let keyColumns = model.keyColumns
    switch model.key {
    case .none:
      break
    case .rawID(let rawType):
      result.append("\(access)typealias ID = Loom.EntityID<\(model.name), \(rawType)>")
    case .bareID:
      if let key = keyColumns.first {
        result.append("\(access)typealias ID = \(key.type.text)")
      }
    case .single:
      if let key = keyColumns.first {
        result.append("\(access)typealias ID = \(key.type.text)")
        result.append("\(access)var id: ID { self.\(key.name) }")
      }
    case .composite:
      result.append(compositeID(keyColumns).joined(separator: "\n"))
      let arguments = keyColumns.map { "\($0.label): self.\($0.name)" }
      let body = CodeLayout.call("ID", arguments, column: 4)
      result.append((["\(access)var id: ID {"] + CodeLayout.indent(body) + ["}"]).joined(separator: "\n"))
    }
    if model.key.isDeclared {
      result.append("\(access)typealias Live = Loom.Live<\(model.name)>")
    }
    result.append(memberwiseInitializer().joined(separator: "\n"))
    result.append(columns().joined(separator: "\n"))
    if model.kind == .table {
      result.append(draft().joined(separator: "\n"))
      result.append(patch().joined(separator: "\n"))
    }
    return result
  }

  // MARK: Initializers

  /// `init(a: A, b: B = x) { self.a = a … }`, starting at `column`.
  private func initializer(parameters: [(name: String, type: String, defaultValue: String?)], column: Int) -> [String] {
    let items = parameters.map { parameter in
      "\(parameter.name): \(parameter.type)" + (parameter.defaultValue.map { " = \($0)" } ?? "")
    }
    var lines = CodeLayout.call("\(access)init", items, tail: " {", column: column)
    lines += parameters.map { "  self.\($0.name) = \($0.name)" }
    lines.append("}")
    return lines
  }

  private func memberwiseInitializer() -> [String] {
    initializer(
      parameters: model.properties.map { ($0.name, $0.type.text, $0.memberwiseDefault) },
      column: 2
    )
  }

  // MARK: Composite ID

  private func compositeID(_ keyColumns: [Column]) -> [String] {
    var lines = ["\(access)struct ID: Loom.EntityIdentifier {"]
    lines += keyColumns.map { "  \(access)var \($0.name): \($0.type.nested)" }
    lines += CodeLayout.indent(
      initializer(parameters: keyColumns.map { ($0.name, $0.type.nested, nil) }, column: 4)
    )
    lines.append("  \(access)static let columnCount: Int = \(keyColumns.count)")
    lines.append("  @LoomCore.DatabaseActor")
    lines.append(
      "  \(access)func bind(to stmt: borrowing LoomCore.StatementHandle, at index: inout LoomCore.ManagedIndex) throws {"
    )
    lines += keyColumns.map { "    " + ColumnCode(column: $0, nested: true).bind("self.\($0.name)") }
    lines.append("  }")
    lines.append("  @LoomCore.DatabaseActor")
    lines.append(
      "  \(access)static func read(from stmt: borrowing LoomCore.StatementHandle, "
        + "at index: inout LoomCore.ManagedIndex) throws -> ID {"
    )
    let arguments = keyColumns.map { "\($0.label): " + ColumnCode(column: $0, nested: true).read }
    lines += CodeLayout.indent(CodeLayout.multilineCall("ID", arguments), by: 2)
    lines.append("  }")
    lines.append("}")
    return lines
  }

  // MARK: Columns

  private func columns() -> [String] {
    let columns = model.columns
    var lines = ["\(access)struct Columns: Loom.ColumnNamespace {"]
    lines += columns.map { "  \(access)let \($0.name): LoomCore.ColumnExpression<\($0.storageType.nested)>" }
    lines.append("  \(access)init(qualifier: String) {")
    lines += columns.map {
      "    self.\($0.name) = LoomCore.ColumnExpression(\(SourceText.stringLiteral($0.sqlName)), of: qualifier)"
    }
    lines.append("  }")
    lines.append("}")
    return lines
  }

  // MARK: Draft

  private func draft() -> [String] {
    let members = DraftMember.members(of: model)
    var lines = ["\(access)struct Draft: Loom.DraftProtocol {"]
    lines.append("  \(access)typealias OwningRecord = \(model.name)")
    lines += members.map { "  \(access)var \($0.column.name): \($0.type)" }
    lines += CodeLayout.indent(
      initializer(parameters: members.map { ($0.column.name, $0.type, $0.defaultValue) }, column: 4)
    )
    lines.append("  \(access)init(_ row: \(model.name)) {")
    let copies = members.map { "\($0.column.label): row.\($0.column.name)" }
    lines += CodeLayout.indent(CodeLayout.call("self.init", copies, column: 6), by: 2)
    lines.append("  }")
    lines.append("}")
    return lines
  }

  // MARK: Patch

  private func patch() -> [String] {
    let fields = model.columns.filter(\.isPatchable)
    let assignments = "[(column: String, binder: \(Self.binderType))]"
    var lines = ["\(access)struct Patch: Loom.PatchProtocol {"]
    lines.append("  \(access)typealias OwningRecord = \(model.name)")
    lines += fields.map { "  \(access)var \($0.name): Loom.Field<\($0.type.nested)> = .unset" }
    lines.append("  \(access)init() {}")
    if fields.isEmpty {
      lines.append("  \(access)var assignments: \(assignments) { [] }")
    } else {
      lines.append("  \(access)var assignments: \(assignments) {")
      lines.append("    var result: \(assignments) = []")
      lines += fields.map { field in
        let column = SourceText.stringLiteral(SourceText.quotedIdentifier(field.sqlName))
        let binder = ColumnCode(column: field, nested: true).patchBinder
        return "    if case .set(let value) = self.\(field.name) { result.append((\(column), \(binder))) }"
      }
      lines.append("    return result")
      lines.append("  }")
    }
    lines.append("}")
    return lines
  }
}

extension Column {
  /// A `Patch` field and a `SET` target: not a key column, not `update: false`, not the version.
  var isPatchable: Bool { !isPrimaryKey && update && !isVersion }

  /// A `Draft` member and a bound `VALUES` slot: not `insert: false`, not the version.
  var isDraftMember: Bool { insert && !isVersion }
}

/// One member of `Draft` (`04-writes.md` §4.1).
struct DraftMember {
  let column: Column
  /// The member's type, written for the nested type.
  let type: String
  let defaultValue: String?
  /// `true` when the member is optional although the column's property is not: a rowid key the
  /// database may assign, or a column with a `.sql` default.
  let isForcedOptional: Bool

  static func members(of model: ModelDeclaration) -> [DraftMember] {
    let keyIsRowID = model.primaryKeyIsRowID
    return model.columns.filter(\.isDraftMember).map { column in
      let written = column.type.nested
      if column.isPrimaryKey, keyIsRowID {
        return DraftMember(
          column: column,
          type: column.isOptional ? written : Column.optional(written),
          defaultValue: "nil",
          isForcedOptional: !column.isOptional
        )
      }
      if column.isPrimaryKey, let fresh = model.freshKeyDefault {
        return DraftMember(column: column, type: written, defaultValue: fresh, isForcedOptional: false)
      }
      switch column.defaultValue {
      case .value(let payload):
        return DraftMember(column: column, type: written, defaultValue: payload.nested, isForcedOptional: false)
      case .sql:
        return DraftMember(
          column: column,
          type: column.isOptional ? written : Column.optional(written),
          defaultValue: "nil",
          isForcedOptional: !column.isOptional
        )
      case nil:
        return DraftMember(
          column: column,
          type: written,
          defaultValue: column.initialValue?.nested,
          isForcedOptional: false
        )
      }
    }
  }
}
