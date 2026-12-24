import SwiftDiagnostics
import SwiftSyntax

/// `@Column` arguments, keys, foreign-key inference and indexes.
extension ModelParser {
  /// The arguments of one `@Column` attribute, read as syntax (`01` §3.5).
  struct ColumnArguments {
    enum Reference {
      case inferred
      case none
      case table(name: String, column: String)
    }

    enum Default {
      case value(ExprSyntax)
      case sql(String)
    }

    var name: String?
    var formerly: [String] = []
    var representation: ExprSyntax?
    var primaryKey = false
    var autoincrement = false
    var unique = false
    var index: Bool?
    var defaultValue: Default?
    var version = false
    var references: Reference = .inferred
    var onDelete = ".restrict"
    var onUpdate = ".cascade"
    var insert = true
    var update = true
    /// The argument nodes by label (`""` for the name), for diagnostics.
    var nodes: [String: LabeledExprSyntax] = [:]
  }

  private static let ignoredOnViews: Set<String> = [
    "autoincrement", "unique", "index", "default", "version", "references", "onDelete", "onUpdate", "insert",
    "update",
  ]
  private static let foreignKeyActions: Set<String> = ["noAction", "restrict", "setNull", "setDefault", "cascade"]

  func columnArguments(of property: StoredProperty) -> ColumnArguments {
    var result = ColumnArguments()
    guard let attribute = property.columnAttribute, case .argumentList(let list) = attribute.arguments else {
      return result
    }
    for argument in list {
      let label = argument.label?.text ?? ""
      let expression = argument.expression
      if kind == .view, Self.ignoredOnViews.contains(label) {
        report(.viewIgnoredColumnArgument, at: argument)
        continue
      }
      result.nodes[label] = argument
      func flag(_ keyPath: WritableKeyPath<ColumnArguments, Bool>) {
        if let value = Literals.bool(expression) {
          result[keyPath: keyPath] = value
        } else {
          report(.nonLiteralArgument, at: expression)
        }
      }
      switch label {
      case "":
        if Literals.isNil(expression) { continue }
        if let value = Literals.string(expression) {
          result.name = value
        } else {
          report(.nonLiteralArgument, at: expression)
        }
      case "formerly":
        if let values = Literals.stringArray(expression) {
          result.formerly = values
          for (value, element) in zip(values, expression.cast(ArrayExprSyntax.self).elements)
          where !Naming.isValidSQLName(value) {
            report(.invalidSQLName, at: element.expression)
          }
        } else {
          report(.nonLiteralArgument, at: expression)
        }
      case "as":
        if Literals.isNil(expression) { continue }
        if let type = Literals.metatype(expression) {
          result.representation = type
        } else {
          report(.nonLiteralArgument, at: expression)
        }
      case "primaryKey": flag(\.primaryKey)
      case "autoincrement": flag(\.autoincrement)
      case "unique": flag(\.unique)
      case "version": flag(\.version)
      case "insert": flag(\.insert)
      case "update": flag(\.update)
      case "index":
        if Literals.isNil(expression) { continue }
        if let value = Literals.bool(expression) {
          result.index = value
        } else {
          report(.nonLiteralArgument, at: expression)
        }
      case "default":
        if Literals.isNil(expression) { continue }
        result.defaultValue = columnDefault(expression)
      case "references":
        if let reference = reference(expression) {
          result.references = reference
        } else {
          report(.nonLiteralArgument, at: expression)
        }
      case "onDelete", "onUpdate":
        guard let action = Literals.enumCase(expression, of: "ForeignKeyAction"), action.arguments == nil,
          Self.foreignKeyActions.contains(action.name)
        else {
          report(.nonLiteralArgument, at: expression)
          continue
        }
        if label == "onDelete" {
          result.onDelete = "." + action.name
        } else {
          result.onUpdate = "." + action.name
        }
      default:
        continue
      }
    }
    return result
  }

  private func columnDefault(_ expression: ExprSyntax) -> ColumnArguments.Default? {
    guard let written = Literals.enumCase(expression, of: "ColumnDefault"), let arguments = written.arguments,
      arguments.count == 1, let payload = arguments.first, payload.label == nil
    else {
      report(.nonLiteralArgument, at: expression)
      return nil
    }
    switch written.name {
    case "sql":
      guard let text = Literals.string(payload.expression) else {
        report(.nonLiteralArgument, at: payload.expression)
        return nil
      }
      return .sql(text)
    case "value":
      guard Self.isConstant(payload.expression) else {
        report(.valueDefaultPayload, at: payload.expression)
        return nil
      }
      return .value(payload.expression)
    default:
      report(.nonLiteralArgument, at: expression)
      return nil
    }
  }

  /// The payloads `default: .value(…)` accepts (`01` §6.9 rule 1): a literal, a number with a
  /// leading `-`, or a reference to a constant written with its type.
  private static func isConstant(_ expression: ExprSyntax) -> Bool {
    if expression.is(IntegerLiteralExprSyntax.self) || expression.is(FloatLiteralExprSyntax.self)
      || expression.is(BooleanLiteralExprSyntax.self)
    {
      return true
    }
    if let string = expression.as(StringLiteralExprSyntax.self) {
      return string.representedLiteralValue != nil
    }
    if let prefix = expression.as(PrefixOperatorExprSyntax.self) {
      return prefix.operator.text == "-"
        && (prefix.expression.is(IntegerLiteralExprSyntax.self) || prefix.expression.is(FloatLiteralExprSyntax.self))
    }
    if let access = expression.as(MemberAccessExprSyntax.self), let base = access.base {
      return access.declName.baseName.tokenKind != .keyword(.self) && isDottedName(base)
    }
    return false
  }

  private static func isDottedName(_ expression: ExprSyntax) -> Bool {
    if expression.is(DeclReferenceExprSyntax.self) { return true }
    if let access = expression.as(MemberAccessExprSyntax.self), let base = access.base {
      return isDottedName(base)
    }
    return false
  }

  private func reference(_ expression: ExprSyntax) -> ColumnArguments.Reference? {
    guard let written = Literals.enumCase(expression, of: "Reference") else { return nil }
    switch (written.name, written.arguments) {
    case ("inferred", nil):
      return .inferred
    case ("none", nil):
      return ColumnArguments.Reference.none
    case ("table", let arguments?):
      let list = Array(arguments)
      guard list.count == 2, list[0].label == nil, list[1].label?.text == "column",
        let table = Literals.string(list[0].expression), let column = Literals.string(list[1].expression)
      else { return nil }
      return .table(name: table, column: column)
    default:
      return nil
    }
  }

  // MARK: Keys (02 §4.1)

  /// Decides the key form and returns the indices of the key properties in `stored`.
  func determineKey(of model: inout ModelDeclaration, arguments: [Int: ColumnArguments]) -> Set<Int> {
    let idColumn = stored.indices.first { stored[$0].bareName == "id" && stored[$0].isColumn }
    let otherID = stored.indices.first { stored[$0].bareName == "id" && !stored[$0].isColumn }
    let explicit = stored.indices.filter { arguments[$0]?.primaryKey == true }
    let elsewhere = explicit.filter { $0 != idColumn }

    if let rawID {
      guard let idColumn else {
        report(.rawIDWithoutIDProperty(name), at: rawID.name)
        return []
      }
      if !isOwnID(stored[idColumn].type) {
        report(.idTypeWithRawID, at: stored[idColumn].type)
      }
      for index in elsewhere {
        report(.primaryKeyWithRawID, at: arguments[index]?.nodes["primaryKey"].map(Syntax.init) ?? Syntax(rawID))
      }
      model.key = .rawID(rawType: TypeShape.text(rawID.initializer.value))
      return [idColumn]
    }
    if let idColumn {
      if isOwnID(stored[idColumn].type) {
        report(.missingRawID, at: stored[idColumn].type)
      }
      if !elsewhere.isEmpty {
        report(.idReservedForPrimaryKey, at: stored[idColumn].nameToken)
      }
      model.key = .bareID
      return [idColumn]
    }
    guard !explicit.isEmpty else { return [] }
    // The macro generates `var id` for these forms, so the model cannot declare one.
    if let computedID {
      report(.reservedName("id"), at: computedID)
    } else if let otherID {
      report(.reservedName("id"), at: stored[otherID].nameToken)
    }
    model.key = explicit.count == 1 ? .single : .composite
    return Set(explicit)
  }

  // MARK: Properties

  func buildProperties(of model: inout ModelDeclaration, arguments: [Int: ColumnArguments], keyIndices: Set<Int>) {
    for index in stored.indices {
      let property = stored[index]
      guard let role = property.role else { continue }
      let type = TypeShape.copied(property.type, model: name)
      let isOptional = property.optionalWrapped != nil
      if TypeShape.mentionsUnqualified("OwningRecord", in: property.type), !isTransient(role) {
        report(.reservedTypeName, at: property.nameToken)
      }
      let initialValue = property.initializer?.trimmedDescription
      switch role {
      case .transient:
        model.properties.append(
          Property(name: property.name, type: type, memberwiseDefault: initialValue ?? "nil", role: .transient)
        )
      case .toOne(let target, let foreignKey):
        model.properties.append(
          Property(
            name: property.name,
            type: type,
            memberwiseDefault: "nil",
            role: .toOne(target: target, foreignKey: foreignKey)
          )
        )
      case .toMany(let element, let inverse):
        model.properties.append(
          Property(
            name: property.name,
            type: type,
            memberwiseDefault: "[]",
            role: .toMany(element: element, inverse: inverse)
          )
        )
      case .column:
        let column = column(
          for: property,
          arguments: arguments[index] ?? ColumnArguments(),
          isKey: keyIndices.contains(index),
          key: model.key
        )
        columnsByProperty[index] = column
        let memberwiseDefault = property.isLet ? nil : initialValue ?? (isOptional ? "nil" : nil)
        model.properties.append(
          Property(name: property.name, type: type, memberwiseDefault: memberwiseDefault, role: .column(column))
        )
      }
    }
  }

  private func isTransient(_ role: StoredProperty.Role) -> Bool {
    if case .transient = role { true } else { false }
  }

  private func column(
    for property: StoredProperty,
    arguments: ColumnArguments,
    isKey: Bool,
    key: Key
  ) -> Column {
    let sqlName = arguments.name ?? Naming.snakeCase(property.bareName)
    if !Naming.isValidSQLName(sqlName) {
      report(.invalidSQLName, at: arguments.nodes[""].map { Syntax($0.expression) } ?? Syntax(property.nameToken))
    }
    var column = Column(
      name: property.name,
      sqlName: sqlName,
      formerNames: arguments.formerly,
      type: TypeShape.copied(property.type, model: name),
      unwrappedType: TypeShape.copied(property.unwrapped, model: name),
      isOptional: property.optionalWrapped != nil
    )
    if let representation = arguments.representation {
      column.representation = self.representation(representation, of: property)
    }
    column.isPrimaryKey = isKey
    column.autoincrement = arguments.autoincrement
    column.unique = arguments.unique
    column.index = arguments.index
    column.isVersion = arguments.version
    column.insert = arguments.insert
    column.update = arguments.update
    switch arguments.defaultValue {
    case .value(let payload): column.defaultValue = .value(TypeShape.copied(payload, model: name))
    case .sql(let text): column.defaultValue = .sql(text)
    case nil: break
    }
    if let initializer = property.initializer, !property.isLet {
      column.initialValue = TypeShape.copied(initializer, model: name)
    }
    if kind == .table {
      column.foreignKey = foreignKey(of: property, arguments: arguments, isKey: isKey, key: key)
    }
    return column
  }

  /// `@Column(as: R.self)`. The representation is copied as written; Loom's own `JSON` gets its
  /// module name, as every library name in the expansion does.
  private func representation(_ written: ExprSyntax, of property: StoredProperty) -> Column.Representation {
    var type = TypeShape.copied(written, model: name)
    var constructor = type
    let parsed = TypeSyntax(stringLiteral: type.text)
    if TypeShape.mentionsUnqualified("OwningRecord", in: parsed) {
      report(.reservedTypeName, at: property.nameToken)
    }
    if let identifier = parsed.as(IdentifierTypeSyntax.self), identifier.name.text == "JSON" {
      type = type.map { "Loom." + $0 }
      constructor = CopiedText("Loom.JSON")
    } else if let member = parsed.as(MemberTypeSyntax.self), member.name.text == "JSON",
      TypeShape.normalized(member.baseType) == "Loom"
    {
      constructor = CopiedText("Loom.JSON")
    }
    return Column.Representation(type: type, constructor: constructor)
  }

  /// Foreign-key inference from the written type (`02` §6.9).
  private func foreignKey(
    of property: StoredProperty,
    arguments: ColumnArguments,
    isKey: Bool,
    key: Key
  ) -> Column.ForeignKey? {
    switch arguments.references {
    case .none:
      return nil
    case .table(let table, let column):
      return .table(name: table, column: column, onDelete: arguments.onDelete, onUpdate: arguments.onUpdate)
    case .inferred:
      // The key property of a `RawID` table names the table's own key, however it is spelled.
      if isKey, case .rawID = key { return nil }
      let unwrapped = property.unwrapped
      if let owner = TypeShape.identifierOwner(unwrapped) {
        return .record(
          target: isOwnType(owner) ? nil : owner,
          onDelete: arguments.onDelete,
          onUpdate: arguments.onUpdate
        )
      }
      // A bare `ID` is the model's own id only where the macro generates a single-column one.
      let hasSingleColumnKey: Bool
      switch key {
      case .rawID, .bareID, .single: hasSingleColumnKey = true
      case .none, .composite: hasSingleColumnKey = false
      }
      if hasSingleColumnKey, !isKey, TypeShape.normalized(unwrapped) == "ID" {
        return .record(target: nil, onDelete: arguments.onDelete, onUpdate: arguments.onUpdate)
      }
      return nil
    }
  }

  // MARK: Column checks (01 §6.6)

  func checkColumns(of model: ModelDeclaration, arguments: [Int: ColumnArguments]) {
    var sawVersion = false
    for index in stored.indices {
      let property = stored[index]
      if case .toMany = property.role, kind == .table, !model.key.isDeclared {
        report(.toManyNeedsPrimaryKey(model: name), at: property.nameToken)
      }
      guard let column = columnsByProperty[index], let arguments = arguments[index] else { continue }
      if column.autoincrement, !(column.isPrimaryKey && model.primaryKeyIsRowID) {
        report(
          .autoincrementRequiresIntKey,
          at: arguments.nodes["autoincrement"].map(Syntax.init) ?? Syntax(property.nameToken)
        )
      }
      if column.isVersion {
        if sawVersion || TypeShape.normalized(property.type) != "Int" || column.representation != nil {
          report(.versionColumn, at: arguments.nodes["version"].map(Syntax.init) ?? Syntax(property.nameToken))
        }
        sawVersion = true
      }
      if !column.insert {
        let node = arguments.nodes["insert"].map(Syntax.init) ?? Syntax(property.nameToken)
        if column.isPrimaryKey {
          report(.insertFalseOnKey(property.bareName), at: node)
        } else if !column.isOptional, column.defaultValue == nil, !column.isVersion {
          report(.insertFalseWithoutDefault(property.bareName), at: node)
        }
      }
      if kind == .table, property.bareName == "assignments", !column.isPrimaryKey, column.update, !column.isVersion {
        // `Patch` would declare the column next to its own `assignments`.
        report(.reservedName("assignments"), at: property.nameToken)
      }
    }
  }

  // MARK: Indexes (01 §3.6)

  func buildIndexes(of model: inout ModelDeclaration, arguments: [Int: ColumnArguments]) {
    func add(_ index: Index, at node: some SyntaxProtocol) {
      let isDuplicate = model.indexes.contains { existing in
        (existing.columns == index.columns && existing.unique == index.unique)
          || (index.name != nil && existing.name == index.name)
      }
      if isDuplicate {
        report(.indexDuplicate, at: node)
      } else {
        model.indexes.append(index)
      }
    }

    for entry in entries {
      switch entry {
      case .property(let index):
        guard kind == .table, let column = columnsByProperty[index], column.index == true else { continue }
        add(
          Index(columns: [column.sqlName], unique: false, name: nil),
          at: arguments[index]?.nodes["index"].map(Syntax.init) ?? Syntax(stored[index].nameToken)
        )
      case .index(let macro):
        if kind == .view {
          report(.viewIndex, at: macro)
        } else if let index = index(from: macro) {
          add(index, at: macro)
        }
      }
    }
  }

  private func index(from macro: MacroExpansionDeclSyntax) -> Index? {
    let macroName = macro.macroName.text
    if let root = macro.genericArgumentClause?.arguments.first?.argument,
      !isOwnType(TypeShape.normalized(root))
    {
      report(.indexRoot(macroName, written: TypeShape.text(root), model: name), at: root)
      return nil
    }
    var columns: [String] = []
    var indexName: String?
    var isValid = true
    for argument in macro.arguments {
      let expression = argument.expression
      if argument.label?.text == "name" {
        if Literals.isNil(expression) { continue }
        guard let value = Literals.string(expression) else {
          report(.nonLiteralArgument, at: expression)
          isValid = false
          continue
        }
        if !Naming.isValidSQLName(value) {
          report(.invalidSQLName, at: expression)
          isValid = false
        }
        indexName = value
        continue
      }
      guard let keyPath = Literals.singlePropertyKeyPath(expression),
        keyPath.root.map({ isOwnType(TypeShape.normalized($0)) }) ?? true
      else {
        report(.indexNotAColumn(expression.trimmedDescription, model: name), at: expression)
        isValid = false
        continue
      }
      let propertyName = Naming.withoutBackticks(keyPath.property.text)
      let match = stored.indices.first { stored[$0].bareName == propertyName && columnsByProperty[$0] != nil }
      guard let match, let column = columnsByProperty[match] else {
        report(.indexNotAColumn(propertyName, model: name), at: keyPath.property)
        isValid = false
        continue
      }
      columns.append(column.sqlName)
    }
    guard isValid else { return nil }
    if columns.isEmpty || Set(columns).count != columns.count {
      report(.indexColumns, at: macro)
      return nil
    }
    return Index(columns: columns, unique: macroName == "Unique", name: indexName)
  }
}
