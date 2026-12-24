/// Emits the extensions `@Table` and `@View` add after the struct: `Record`, `Identified`,
/// `TableRecord` or `ViewRecord`, `IdentifiedTableRecord` and `Equatable`
/// (`01-models-and-macros.md` §4, `02-identifiers.md` §4, `05-relationships.md` §4).
///
/// The extensions name the model by `qualifiedName` and keep `Self` as it is written, because
/// there `Self` is the model.
struct ExtensionEmitter {
  let model: ModelDeclaration
  /// `true` when the compiler listed `Equatable` among the conformances to add (`01` §6.5).
  let addsEquatable: Bool

  private var access: String { model.access }
  private var type: String { model.qualifiedName }
  private var sql: StaticSQL { StaticSQL(model: model) }
  private static let binderType = "LoomCore.Database.ManagedBinder"

  /// How a string constant is laid out.
  private enum Wrap {
    /// On the line of its declaration.
    case never
    /// On a continuation line.
    case always
    /// On a continuation line when the literal is longer than `longLiteral` characters.
    case whenLong
  }

  /// The longest literal `selectList` and `selectByIDSQL` keep on the declaration's line. The
  /// specs' examples fix it: the 71-character `selectByIDSQL` of `User` stays on the line and
  /// the 72-character `selectList` of `Membership` wraps.
  private static let longLiteral = 71

  func extensions() -> [String] {
    var result = [record()]
    if model.key.isDeclared {
      result.append(identified())
    }
    switch model.kind {
    case .table:
      result.append(tableRecord())
      if model.key.isDeclared {
        result.append(identifiedTableRecord())
      }
    case .view:
      result.append("extension \(type): Loom.ViewRecord {}")
    }
    if addsEquatable {
      result.append("extension \(type): Equatable {}")
    }
    return result
  }

  private func block(_ conformance: String, _ lines: [String]) -> String {
    (["extension \(type): \(conformance) {"] + CodeLayout.indent(lines) + ["}"]).joined(separator: "\n")
  }

  /// `static let name: String = #"…"#`. Returns the lines and whether the literal wrapped.
  private func constant(_ name: String, _ value: String, _ wrap: Wrap) -> (lines: [String], wrapped: Bool) {
    let literal = SourceText.rawStringLiteral(value)
    let head = "\(access)static let \(name): String ="
    let wraps: Bool
    switch wrap {
    case .never: wraps = false
    case .always: wraps = true
    case .whenLong: wraps = literal.count > Self.longLiteral
    }
    return wraps ? ([head, "  " + literal], true) : (["\(head) \(literal)"], false)
  }

  private func binder(_ name: String, _ parameter: String, _ binds: [String]) -> [String] {
    var lines = ["\(access)static func \(name)(_ \(parameter)) -> \(Self.binderType) {"]
    if binds.isEmpty {
      lines.append("  { _, _ in }")
    } else {
      lines.append("  { stmt, index in")
      lines += CodeLayout.indent(binds, by: 2)
      lines.append("  }")
    }
    lines.append("}")
    return lines
  }

  // MARK: Record

  private func record() -> String {
    let columns = model.columns
    var lines = [
      "\(access)static let tableName: String = \(SourceText.stringLiteral(model.tableName))",
      "\(access)static let columnNames: [String] = \(SourceText.stringArrayLiteral(columns.map(\.sqlName)))",
      "\(access)static let columns: Columns = Columns(qualifier: \(SourceText.stringLiteral(model.tableName)))",
    ]
    let selectList = constant("selectList", sql.selectList, .whenLong)
    lines += selectList.lines
    if selectList.wrapped { lines.append("") }

    lines.append("@LoomCore.DatabaseActor")
    lines.append(
      "\(access)static func read(from stmt: borrowing LoomCore.StatementHandle, "
        + "startingAt index: inout LoomCore.ManagedIndex) throws -> \(type) {"
    )
    let arguments = model.properties.compactMap { property -> String? in
      switch property.role {
      case .column(let column): "\(property.label): " + ColumnCode(column: column, nested: false).read
      case .toOne: "\(property.label): nil"
      case .toMany: "\(property.label): []"
      case .transient: nil
      }
    }
    let construction =
      arguments.count == 1 ? ["\(type)(\(arguments[0]))"] : CodeLayout.multilineCall(type, arguments)
    lines += CodeLayout.indent(construction)
    lines.append("}")

    if model.hasRelationships {
      lines.append("")
      lines.append("\(access)static let hasRelationships: Bool = true")
      lines.append("@LoomCore.DatabaseActor")
      lines.append(
        "\(access)static func loadRelationships(into rows: inout [\(type)], "
          + "on database: LoomCore.Database) async throws {"
      )
      for property in model.properties {
        switch property.role {
        case .toOne(let target, let foreignKey):
          lines.append("  try await Loom.RelationshipLoader.loadToOne(")
          lines.append(
            "    &rows, into: \\.\(property.name), foreignKey: \\.\(foreignKey), target: \(target).self, on: database)"
          )
        case .toMany(let element, let inverse):
          let name = SourceText.stringLiteral(Naming.withoutBackticks(property.name))
          lines.append("  try await Loom.RelationshipLoader.loadToMany(")
          lines.append(
            "    &rows, into: \\.\(property.name), child: \(element).self, inverse: \(inverse ?? "nil"), "
              + "property: \(name), on: database)"
          )
        case .column, .transient:
          continue
        }
      }
      lines.append("}")
    }
    return block("Loom.Record", lines)
  }

  // MARK: Identified

  private func identified() -> String {
    let keyColumns = model.keyColumns
    let isRowID = model.primaryKeyIsRowID
    var lines = [
      "\(access)static let primaryKeyColumns: [String] = "
        + SourceText.stringArrayLiteral(keyColumns.map(\.sqlName))
    ]
    lines += constant("primaryKeyPredicate", sql.primaryKeyPredicate, .never).lines
    lines.append("\(access)static let primaryKeyIsRowID: Bool = \(isRowID)")
    if isRowID {
      // `id` is the `EntityID` of a `RawID` key and the integer itself for a bare key.
      let value = if case .rawID = model.key { "id.rawValue" } else { "id" }
      lines.append("\(access)static func rowID(of id: ID) -> Int64? { Int64(\(value)) }")
    }
    lines += constant("selectByIDSQL", sql.selectByID, .whenLong).lines
    lines += constant("existsByIDSQL", sql.existsByID, .never).lines
    return block("Loom.Identified", lines)
  }

  // MARK: TableRecord

  private func tableRecord() -> String {
    var lines = schema()
    lines += foreignKeyDescriptors()
    lines.append("")
    lines += constant("insertSQL", sql.insert, .always).lines
    lines += constant("insertIfAbsentSQL", sql.insertIfAbsent, .always).lines
    let members = DraftMember.members(of: model)
    lines += binder(
      "insertBinder",
      "draft: Draft",
      members.map { member in
        ColumnCode(column: member.column, nested: false)
          .bind("draft.\(member.column.name)", forcedOptional: member.isForcedOptional)
      }
    )
    lines += binder("insertBinder", "row: \(type)", rowBinds(model.columns.filter(\.isDraftMember)))
    return block("Loom.TableRecord", lines)
  }

  private func rowBinds(_ columns: [Column]) -> [String] {
    columns.map { ColumnCode(column: $0, nested: false).bind("row.\($0.name)") }
  }

  private func list(_ label: String, _ items: [String]) -> [String] {
    if items.isEmpty { return ["  \(label): [],"] }
    return ["  \(label): ["] + items.map { "    \($0)," } + ["  ],"]
  }

  private func schema() -> [String] {
    let columns = model.columns
    let isRowID = model.primaryKeyIsRowID
    var lines = ["\(access)static let schema: Loom.TableSchema = Loom.TableSchema("]
    lines.append("  name: \(SourceText.stringLiteral(model.tableName)),")
    lines.append("  formerNames: \(SourceText.stringArrayLiteral(model.formerNames)),")
    lines += list("columns", columns.map(columnSchema))
    lines.append("  primaryKey: \(SourceText.stringArrayLiteral(model.keyColumns.map(\.sqlName))),")
    lines.append("  autoincrement: \(isRowID && model.keyColumns.contains(where: \.autoincrement)),")
    lines += list("foreignKeys", columns.compactMap(foreignKeySchema))
    lines += list("indexes", model.indexes.map(indexSchema))
    lines.append("  uniques: [],")
    lines.append("  checks: [\(model.checks.map(CodeLayout.literal).joined(separator: ", "))],")
    lines.append("  strict: \(model.strict),")
    lines.append("  withoutRowID: \(model.withoutRowID)")
    lines.append(")")
    return lines
  }

  private func columnSchema(_ column: Column) -> String {
    var arguments = [
      "name: \(SourceText.stringLiteral(column.sqlName))",
      "storage: .strict(\(column.storageBase.text).defaultSQLStorageType)",
      "nullable: \(column.isOptional)",
    ]
    if let defaultSQL = defaultSQL(of: column) {
      arguments.append("defaultSQL: \(defaultSQL)")
    }
    if column.unique {
      arguments.append("unique: true")
    }
    if !column.formerNames.isEmpty {
      arguments.append("formerNames: \(SourceText.stringArrayLiteral(column.formerNames))")
    }
    return "Loom.ColumnSchema(\(arguments.joined(separator: ", ")))"
  }

  /// The `defaultSQL:` argument (`01` §6.9): `"0"` for the version column, the `.sql` text in one
  /// pair of parentheses, or an expression that renders the `.value` literal in its stored form.
  private func defaultSQL(of column: Column) -> String? {
    if column.isVersion { return SourceText.stringLiteral("0") }
    switch column.defaultValue {
    case .sql(let text):
      return SourceText.stringLiteral("(\(text))")
    case .value(let payload):
      let typed = "\(payload.text) as \(column.unwrappedType.text)"
      if let representation = column.representation {
        return "try! \(representation.constructor.text)(\(typed)).asSQLLiteral()"
      }
      return "try! (\(typed)).asSQLLiteral()"
    case nil:
      return nil
    }
  }

  private func foreignKeySchema(_ column: Column) -> String? {
    guard let foreignKey = column.foreignKey else { return nil }
    var arguments = ["columns: \(SourceText.stringArrayLiteral([column.sqlName]))"]
    switch foreignKey {
    case .record(let target, let onDelete, let onUpdate):
      arguments += ["target: \(target ?? type).self", "onDelete: \(onDelete)", "onUpdate: \(onUpdate)"]
    case .table(let name, let targetColumn, let onDelete, let onUpdate):
      arguments += [
        "targetTable: \(SourceText.stringLiteral(name))",
        "targetColumns: \(SourceText.stringArrayLiteral([targetColumn]))",
        "onDelete: \(onDelete)", "onUpdate: \(onUpdate)",
      ]
    }
    if column.index == false {
      arguments.append("index: false")
    }
    return "Loom.ForeignKeySchema(\(arguments.joined(separator: ", ")))"
  }

  private func indexSchema(_ index: Index) -> String {
    var arguments = ["columns: \(SourceText.stringArrayLiteral(index.columns))"]
    if index.unique {
      arguments.append("unique: true")
    }
    if let name = index.name {
      arguments.append("name: \(SourceText.stringLiteral(name))")
    }
    return "Loom.IndexSchema(\(arguments.joined(separator: ", ")))"
  }

  /// `foreignKeys`: one descriptor per foreign key inferred from a typed id (`02` §6.9).
  private func foreignKeyDescriptors() -> [String] {
    let descriptors = model.columns.compactMap { column -> String? in
      guard case .record(let target, _, _) = column.foreignKey else { return nil }
      return "Loom.ForeignKeyDescriptor(column: \(SourceText.stringLiteral(column.sqlName)), "
        + "target: \(target ?? type).self, keyPath: \\\(type).\(column.name), nullable: \(column.isOptional))"
    }
    let head = "\(access)static let foreignKeys: [Loom.ForeignKeyDescriptor] ="
    if descriptors.isEmpty { return ["\(head) []"] }
    return ["\(head) ["] + descriptors.map { "  \($0)," } + ["]"]
  }

  // MARK: IdentifiedTableRecord

  /// Always in this order: `versionColumn`, `deleteByIDSQL`, `updateSQL`, `updateBinder`,
  /// `upsertSQL`, `upsertUpdatesOnConflict`.
  private func identifiedTableRecord() -> String {
    let sql = self.sql
    let version = model.versionColumn
    let versionName = version.map { SourceText.stringLiteral($0.sqlName) } ?? "nil"
    var lines = ["\(access)static let versionColumn: String? = \(versionName)"]
    lines += constant("deleteByIDSQL", sql.deleteByID, .never).lines
    lines += constant("updateSQL", sql.update, .always).lines
    // The `SET` values, then the key, then the expected version.
    var binds = rowBinds(sql.hasUpdate ? sql.updateColumns : [])
    binds += rowBinds(model.keyColumns)
    if let version {
      binds += rowBinds([version])
    }
    lines += binder("updateBinder", "row: \(type)", binds)
    lines += constant("upsertSQL", sql.upsert, .always).lines
    lines.append("\(access)static let upsertUpdatesOnConflict = \(sql.upsertUpdatesOnConflict)")
    return block("Loom.IdentifiedTableRecord", lines)
  }
}
