import SwiftDiagnostics
import SwiftSyntax

/// Builds a `ModelDeclaration` from a `@Table` or `@View` struct and collects every diagnostic
/// the specs define for it. A model with an error yields no declaration and therefore no
/// expansion: the generated code would only repeat the problem in less readable places.
final class ModelParser {
  /// A stored, non-static property of the struct body, before and after classification.
  struct StoredProperty {
    enum Role {
      case column
      case transient
      case toOne(target: String, foreignKey: String)
      case toMany(element: String, inverse: String?)
    }

    let declaration: VariableDeclSyntax
    let nameToken: TokenSyntax
    let isLet: Bool
    /// The type annotation and the initial value as they stand in the source tree, so that a
    /// diagnostic can point at them.
    let type: TypeSyntax
    let initializer: ExprSyntax?
    var columnAttribute: AttributeSyntax?
    var transientAttribute: AttributeSyntax?
    var relationAttribute: AttributeSyntax?
    var role: Role?

    /// The name as written, backticks included.
    var name: String { nameToken.text }
    var bareName: String { Naming.withoutBackticks(nameToken.text) }
    var optionalWrapped: TypeSyntax? { TypeShape.optionalWrapped(type) }
    var unwrapped: TypeSyntax { optionalWrapped ?? type }
    var isColumn: Bool {
      if case .column = role { true } else { false }
    }
  }

  /// What the body declares that `schema.indexes` depends on, in source order.
  enum BodyEntry {
    case property(Int)
    case index(MacroExpansionDeclSyntax)
  }

  let kind: ModelDeclaration.Kind
  let attribute: AttributeSyntax
  let declaration: StructDeclSyntax
  /// The struct's own name.
  let name: String
  let qualifiedName: String
  private(set) var diagnostics: [Diagnostic] = []

  var stored: [StoredProperty] = []
  var entries: [BodyEntry] = []
  var rawID: TypeAliasDeclSyntax?
  var computedID: TokenSyntax?
  var initializers: [InitializerDeclSyntax] = []
  var hasDefinition = false
  /// `@Relation(via:)` arguments whose named sibling is checked once every role is known.
  var pendingVia: [(property: Int, sibling: TokenSyntax)] = []
  /// The columns built so far, by their index in `stored`.
  var columnsByProperty: [Int: Column] = [:]

  init(kind: ModelDeclaration.Kind, attribute: AttributeSyntax, declaration: StructDeclSyntax, qualifiedName: String) {
    self.kind = kind
    self.attribute = attribute
    self.declaration = declaration
    self.name = Naming.withoutBackticks(declaration.name.text)
    self.qualifiedName = qualifiedName
  }

  var hasErrors: Bool {
    diagnostics.contains { $0.diagMessage.severity == .error }
  }

  func report(_ diagnostic: LoomDiagnostic, at node: some SyntaxProtocol, fixIts: [FixIt] = []) {
    diagnostics.append(diagnostic.at(node, fixIts: fixIts))
  }

  /// Parses the declaration. Returns `nil` when an error was reported.
  func parse() -> ModelDeclaration? {
    var model = ModelDeclaration(
      kind: kind,
      name: name,
      qualifiedName: qualifiedName,
      access: Self.accessModifier(of: declaration),
      tableName: Naming.snakeCase(name)
    )
    checkModelName()
    parseModelArguments(into: &model)
    scanMembers()
    classifyProperties()

    var arguments: [Int: ColumnArguments] = [:]
    for index in stored.indices where stored[index].isColumn {
      arguments[index] = columnArguments(of: stored[index])
    }
    let keyIndices = determineKey(of: &model, arguments: arguments)
    buildProperties(of: &model, arguments: arguments, keyIndices: keyIndices)
    checkColumns(of: model, arguments: arguments)
    buildIndexes(of: &model, arguments: arguments)
    checkModel(model)
    return hasErrors ? nil : model
  }

  // MARK: The model itself

  /// The names of the model as a type may be spelled inside its own body: `Inner`, `Outer.Inner`.
  var ownNames: Set<String> {
    let components = qualifiedName.split(separator: ".").map(String.init)
    var names: Set<String> = [name]
    for start in components.indices {
      names.insert(components[start...].joined(separator: "."))
    }
    return names
  }

  /// `true` when `spelling`, a type without trivia, names the model: `Self`, or one of `ownNames`.
  func isOwnType(_ spelling: String) -> Bool {
    spelling == "Self" || ownNames.contains(spelling)
  }

  /// `true` when the type is the model's `ID` in one of its three spellings: `ID`, `Self.ID`,
  /// `<Model>.ID`.
  func isOwnID(_ type: TypeSyntax) -> Bool {
    if TypeShape.normalized(type) == "ID" { return true }
    guard let owner = TypeShape.identifierOwner(type) else { return false }
    return isOwnType(owner)
  }

  private static func accessModifier(of declaration: StructDeclSyntax) -> String {
    for modifier in declaration.modifiers {
      switch modifier.name.tokenKind {
      case .keyword(.public): return "public "
      case .keyword(.package): return "package "
      default: continue
      }
    }
    return ""
  }

  private static let reservedModelNames: Set<String> = ["ID", "Live", "Columns", "Draft", "Patch", "OwningRecord"]

  private func checkModelName() {
    if Self.reservedModelNames.contains(name) {
      report(.reservedName(name), at: declaration.name)
    }
  }

  private func parseModelArguments(into model: inout ModelDeclaration) {
    var nameNode: Syntax = Syntax(declaration.name)
    var sawName = false
    if case .argumentList(let list) = attribute.arguments {
      for argument in list {
        let expression = argument.expression
        switch argument.label?.text {
        case nil:
          if Literals.isNil(expression), kind == .table { continue }
          guard let value = Literals.string(expression) else {
            report(.nonLiteralArgument, at: expression)
            continue
          }
          model.tableName = value
          nameNode = Syntax(expression)
          sawName = true
        case "formerly":
          if let values = Literals.stringArray(expression) {
            model.formerNames = values
            for (value, element) in zip(values, expression.cast(ArrayExprSyntax.self).elements)
            where !Naming.isValidSQLName(value) {
              report(.invalidSQLName, at: element.expression)
            }
          } else {
            report(.nonLiteralArgument, at: expression)
          }
        case "strict":
          if let value = Literals.bool(expression) {
            model.strict = value
          } else {
            report(.nonLiteralArgument, at: expression)
          }
        case "withoutRowID":
          if let value = Literals.bool(expression) {
            model.withoutRowID = value
          } else {
            report(.nonLiteralArgument, at: expression)
          }
        case "checks":
          if let values = Literals.stringArray(expression) {
            model.checks = values
          } else {
            report(.nonLiteralArgument, at: expression)
          }
        default:
          continue
        }
      }
    }
    if kind == .view, !sawName {
      // `@View` without its name does not type-check; nothing to add to the compiler's error.
      return
    }
    if !Naming.isValidSQLName(model.tableName) {
      report(.invalidSQLName, at: nameNode)
    } else if kind == .table, model.tableName.lowercased() == "excluded" {
      report(.namedExcluded, at: nameNode)
    }
  }

  // MARK: Members

  private static let reservedMemberNames: Set<String> = ["ID", "Live", "Columns", "Draft", "Patch", "Loom", "LoomCore"]
  private static let reservedStaticNames: Set<String> = [
    "schema", "columns", "tableName", "columnNames", "selectList", "foreignKeys", "hasRelationships",
    "primaryKeyColumns", "primaryKeyPredicate", "primaryKeyIsRowID", "rowID", "versionColumn",
    "upsertUpdatesOnConflict", "read", "loadRelationships",
  ]
  /// Attributes of the language that may stand on a stored property; any other attribute that
  /// is not one of Loom's is taken for a property wrapper.
  private static let languageAttributes: Set<String> = [
    "available", "usableFromInline", "preconcurrency", "objc", "nonobjc",
  ]

  private func checkMemberName(_ token: TokenSyntax, isStatic: Bool) {
    let text = Naming.withoutBackticks(token.text)
    if Self.reservedMemberNames.contains(text) {
      report(.reservedName(text), at: token)
    } else if isStatic,
      Self.reservedStaticNames.contains(text) || text.hasSuffix("SQL") || text.hasSuffix("Binder")
    {
      report(.reservedName(text), at: token)
    }
  }

  private static func isStatic(_ modifiers: DeclModifierListSyntax) -> Bool {
    modifiers.contains { $0.name.tokenKind == .keyword(.static) || $0.name.tokenKind == .keyword(.class) }
  }

  private func scanMembers() {
    for member in declaration.memberBlock.members {
      let member = member.decl
      if member.is(IfConfigDeclSyntax.self) {
        report(.conditionalCompilation, at: member)
      } else if let alias = member.as(TypeAliasDeclSyntax.self) {
        checkMemberName(alias.name, isStatic: false)
        if alias.name.text == "RawID" { rawID = alias }
      } else if let nested = member.as(StructDeclSyntax.self) {
        checkMemberName(nested.name, isStatic: false)
      } else if let nested = member.as(EnumDeclSyntax.self) {
        checkMemberName(nested.name, isStatic: false)
      } else if let nested = member.as(ClassDeclSyntax.self) {
        checkMemberName(nested.name, isStatic: false)
      } else if let nested = member.as(ActorDeclSyntax.self) {
        checkMemberName(nested.name, isStatic: false)
      } else if let function = member.as(FunctionDeclSyntax.self) {
        checkMemberName(function.name, isStatic: Self.isStatic(function.modifiers))
      } else if let initializer = member.as(InitializerDeclSyntax.self) {
        initializers.append(initializer)
      } else if let macro = member.as(MacroExpansionDeclSyntax.self) {
        if macro.macroName.text == "Index" || macro.macroName.text == "Unique" {
          entries.append(.index(macro))
        }
      } else if let variable = member.as(VariableDeclSyntax.self) {
        scan(variable)
      }
    }
  }

  private func scan(_ variable: VariableDeclSyntax) {
    let isStatic = Self.isStatic(variable.modifiers)
    let isLazy = variable.modifiers.contains { $0.name.tokenKind == .keyword(.lazy) }
    var loomAttributes: [String: AttributeSyntax] = [:]
    var foreignAttribute: AttributeSyntax?
    for element in variable.attributes {
      guard case .attribute(let attribute) = element else { continue }
      var written = TypeShape.normalized(attribute.attributeName)
      if written.hasPrefix("Loom.") { written.removeFirst("Loom.".count) }
      switch written {
      case "Column", "Transient", "Relation":
        loomAttributes[written] = attribute
      default:
        if !Self.languageAttributes.contains(written), foreignAttribute == nil { foreignAttribute = attribute }
      }
    }

    for binding in variable.bindings {
      guard let pattern = binding.pattern.as(IdentifierPatternSyntax.self) else {
        if !isStatic, !isLazy, Self.isStored(binding) {
          report(.missingTypeAnnotation(binding.pattern.trimmedDescription), at: binding.pattern)
        }
        continue
      }
      let nameToken = pattern.identifier
      checkMemberName(nameToken, isStatic: isStatic)
      if isStatic {
        if nameToken.text == "definition" { hasDefinition = true }
        continue
      }
      if isLazy { continue }
      guard Self.isStored(binding) else {
        if nameToken.text == "id" { computedID = nameToken }
        if let relation = loomAttributes["Relation"] {
          report(kind == .view ? .onView(target: Self.writtenType(of: binding)) : .notARelationship, at: relation)
        }
        continue
      }
      if let foreignAttribute {
        report(.propertyWrapper, at: foreignAttribute)
        continue
      }
      guard let type = binding.typeAnnotation?.type else {
        report(.missingTypeAnnotation(Naming.withoutBackticks(nameToken.text)), at: nameToken)
        continue
      }
      let property = StoredProperty(
        declaration: variable,
        nameToken: nameToken,
        isLet: variable.bindingSpecifier.tokenKind == .keyword(.let),
        type: type,
        initializer: binding.initializer?.value,
        columnAttribute: loomAttributes["Column"],
        transientAttribute: loomAttributes["Transient"],
        relationAttribute: loomAttributes["Relation"]
      )
      if isOwnType(TypeShape.normalized(property.unwrapped)) {
        // A struct cannot store itself, whatever the property was meant to be (05 §4.4).
        report(.selfToOne(property: property.bareName, model: name), at: nameToken)
        continue
      }
      entries.append(.property(stored.count))
      stored.append(property)
    }
  }

  private static func writtenType(of binding: PatternBindingSyntax) -> String {
    guard let type = binding.typeAnnotation?.type.trimmed else { return "X" }
    let unwrapped = TypeShape.optionalWrapped(type) ?? type
    return TypeShape.text(TypeShape.arrayElement(unwrapped) ?? unwrapped)
  }

  /// A binding is stored when it has no accessor block or only observers (`01` §6.1).
  private static func isStored(_ binding: PatternBindingSyntax) -> Bool {
    guard let block = binding.accessorBlock else { return true }
    switch block.accessors {
    case .getter:
      return false
    case .accessors(let accessors):
      return accessors.allSatisfy { accessor in
        accessor.accessorSpecifier.tokenKind == .keyword(.willSet)
          || accessor.accessorSpecifier.tokenKind == .keyword(.didSet)
      }
    }
  }

  // MARK: Model-level checks

  private func checkModel(_ model: ModelDeclaration) {
    if kind == .view, !hasDefinition {
      report(.viewMissingDefinition, at: attribute)
    }
    let columns = model.columns
    if columns.isEmpty {
      // A model whose only properties were refused already has its diagnostics.
      if !hasErrors { report(.noColumns(name), at: declaration.name) }
      return
    }
    if kind == .table {
      if columns.allSatisfy({ !$0.insert }) {
        report(.noInsertableColumn(name), at: declaration.name)
      }
      if model.withoutRowID, !model.key.isDeclared, let node = modelArgument("withoutRowID") {
        report(.withoutRowIDWithoutKey, at: node)
      }
    }
    checkMemberwiseInitializer(model)
  }

  private func modelArgument(_ label: String) -> LabeledExprSyntax? {
    guard case .argumentList(let list) = attribute.arguments else { return nil }
    return list.first { $0.label?.text == label }
  }

  /// An `init` in the body with the labels and written types of the generated one cannot exist
  /// next to it (`01` §6.7).
  private func checkMemberwiseInitializer(_ model: ModelDeclaration) {
    let generated = model.properties.map { property in
      (label: Naming.withoutBackticks(property.name), type: property.type.text.filter { !$0.isWhitespace })
    }
    for initializer in initializers {
      let parameters = initializer.signature.parameterClause.parameters
      guard parameters.count == generated.count else { continue }
      let matches = zip(parameters, generated).allSatisfy { parameter, expected in
        Naming.withoutBackticks(parameter.firstName.text) == expected.label
          && TypeShape.normalized(parameter.type).filter { !$0.isWhitespace } == expected.type
      }
      if matches {
        let signature = "init(" + generated.map { $0.label + ":" }.joined() + ")"
        report(.memberwiseInitConflict(signature, kind.attributeName), at: initializer.initKeyword)
      }
    }
  }
}
