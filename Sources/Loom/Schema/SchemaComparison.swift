import Foundation
import LoomCore

// Reading a live schema and comparing it (`09-schema-and-migrations.md` §6.4 and §6.16).

/// A foreign-key constraint in the form two of them are compared in.
struct ForeignKeyShape: Sendable {
  var parent: String
  var columns: [String]
  var parentColumns: [String]
  var onDelete: String
  var onUpdate: String

  /// Equal for equal constraints; names fold as SQLite folds them (§6.18 rule 59).
  var key: String {
    [
      SQLName.folded(parent),
      columns.map(SQLName.folded).joined(separator: ","),
      parentColumns.map(SQLName.folded).joined(separator: ","),
      onDelete.uppercased(),
      onUpdate.uppercased(),
    ].joined(separator: "|")
  }

  var text: String {
    "FOREIGN KEY (\(columns.joined(separator: ", "))) REFERENCES \(parent) "
      + "(\(parentColumns.joined(separator: ", "))) ON DELETE \(onDelete.uppercased()) "
      + "ON UPDATE \(onUpdate.uppercased())"
  }
}

/// An index or uniqueness rule as the pragmas report it.
struct LiveIndex: Sendable {
  var name: String
  var unique: Bool
  /// `c` (`CREATE INDEX`), `u` (a `UNIQUE` constraint) or `pk`.
  var origin: String
  var partial: Bool
  /// The key columns; `nil` for an expression.
  var columns: [String?]
  /// The stored `CREATE INDEX` text; read for the strict comparison only.
  var sql: String?

  var hasExpression: Bool { columns.contains { $0 == nil } }
  var foldedColumns: [String] { columns.map { SQLName.folded($0 ?? "") } }
  var text: String {
    "(\(columns.map { $0 ?? "<expression>" }.joined(separator: ", ")))\(unique ? " unique" : " not unique")"
      + (partial ? " partial" : "")
  }
}

/// One table of a database, read through the pragmas and the scanner of rule 26.
struct LiveTable: Sendable {
  var name: String
  var strict: Bool
  var withoutRowID: Bool
  var columns: [Database.ColumnInfo]
  var foreignKeys: [ForeignKeyShape]
  var indexes: [LiveIndex]
  var stored: StoredTableText

  var primaryKey: [String] {
    columns.filter { $0.pk > 0 }.sorted { $0.pk < $1.pk }.map(\.name)
  }

  /// The single `INTEGER` key column of a rowid table, which never holds NULL whatever its
  /// `notnull` says (rule 24).
  var rowIDAlias: String? {
    let key = columns.filter { $0.pk > 0 }
    guard !withoutRowID, key.count == 1, SQLName.folded(key[0].type) == "integer" else { return nil }
    return key[0].name
  }
}

/// What a table is expected to be: a model's `TableSchema`, or, in the strict comparison, the
/// same table of the fresh database.
struct ExpectedTable: Sendable {
  struct Column: Sendable {
    var name: String
    var storage: SQLStorageType
    var notNull: Bool
    var defaultSQL: String?
    var formerNames: [String]
  }

  var name: String
  var strict: Bool
  var withoutRowID: Bool
  var columns: [Column]
  var primaryKey: [String]
  var autoincrement: Bool
  var foreignKeys: [ForeignKeyShape]
  var checks: [String]

  init(_ schema: TableSchema) throws {
    name = schema.name
    strict = schema.strict
    withoutRowID = schema.withoutRowID
    primaryKey = schema.primaryKey
    autoincrement = schema.autoincrement
    checks = schema.checks.map(SQLText.normalizedExpression)
    columns = schema.columns.map { column in
      Column(
        name: column.name,
        storage: column.storage,
        // Columns of a key are NOT NULL regardless of optionality (§6.1 rule 2).
        notNull: !column.nullable || schema.primaryKey.contains { SQLName.equal($0, column.name) },
        defaultSQL: column.defaultSQL.map(SQLText.normalizedExpression),
        formerNames: column.formerNames
      )
    }
    foreignKeys = try schema.foreignKeys.map { foreignKey in
      let target = try foreignKey.resolvedTarget(referencingTable: schema.name)
      return ForeignKeyShape(
        parent: target.table,
        columns: foreignKey.columns,
        parentColumns: target.columns,
        onDelete: foreignKey.onDelete.rawValue,
        onUpdate: foreignKey.onUpdate.rawValue
      )
    }
  }

  init(_ table: LiveTable) {
    name = table.name
    strict = table.strict
    withoutRowID = table.withoutRowID
    primaryKey = table.primaryKey
    autoincrement = table.stored.autoincrement
    checks = table.stored.checks
    columns = table.columns.map { column in
      Column(
        name: column.name,
        storage: SQLStorageType.strict(column.type),
        notNull: column.notNull,
        defaultSQL: table.stored.defaults[SQLName.folded(column.name)],
        formerNames: []
      )
    }
    foreignKeys = table.foreignKeys
  }
}

@DatabaseActor
enum SchemaComparison {
  // MARK: Reading

  static func isInternalName(_ name: String) -> Bool {
    let folded = SQLName.folded(name)
    return folded.hasPrefix("sqlite_") || folded.hasPrefix("_loom_")
  }

  static func storedSQL(type: String, name: String, on db: Database) async throws -> String? {
    try await db.cached {
      try await db.query(
        raw: #"SELECT "sql" FROM "sqlite_schema" WHERE "type" = ? AND "name" = ? COLLATE NOCASE"#,
        binding: type,
        name
      ) { stmt, index, _ in try String?.column(of: stmt, at: &index) }.first.flatMap { $0 }
    }
  }

  static func readTable(
    _ info: Database.TableInfo,
    on db: Database,
    includingIndexSQL: Bool = false
  ) async throws -> LiveTable {
    try await db.cached {
      let columns = try await db.tableInfo(info.name)

      // The rows that share an `id` are one constraint.
      var constraints: [Int32: [Database.ForeignKeyInfo]] = [:]
      for row in try await db.foreignKeyList(info.name) {
        constraints[row.id, default: []].append(row)
      }
      var foreignKeys: [ForeignKeyShape] = []
      for id in constraints.keys.sorted() {
        let rows = (constraints[id] ?? []).sorted { $0.seq < $1.seq }
        guard let first = rows.first else { continue }
        var parentColumns = rows.compactMap(\.to)
        if parentColumns.count != rows.count {
          // `REFERENCES "parent"` without a column list: the parent's key, in key order.
          parentColumns = try await db.tableInfo(first.table)
            .filter { $0.pk > 0 }.sorted { $0.pk < $1.pk }.map(\.name)
        }
        foreignKeys.append(
          ForeignKeyShape(
            parent: first.table,
            columns: rows.map(\.from),
            parentColumns: parentColumns,
            onDelete: first.onDelete,
            onUpdate: first.onUpdate
          )
        )
      }

      var indexes: [LiveIndex] = []
      for index in try await db.indexList(info.name) {
        let keyColumns = try await db.indexInfo(index.name)
          .filter(\.key).sorted { $0.seqno < $1.seqno }.map(\.name)
        var sql: String?
        if includingIndexSQL, index.origin == "c" {
          sql = try await storedSQL(type: "index", name: index.name, on: db)
        }
        indexes.append(
          LiveIndex(
            name: index.name,
            unique: index.unique,
            origin: index.origin,
            partial: index.partial,
            columns: keyColumns,
            sql: sql
          )
        )
      }

      let sql = try await storedSQL(type: "table", name: info.name, on: db) ?? ""
      return LiveTable(
        name: info.name,
        strict: info.strict,
        withoutRowID: info.withoutRowid,
        columns: columns,
        foreignKeys: foreignKeys,
        indexes: indexes,
        stored: StoredTableText(createTableSQL: sql)
      )
    }
  }

  // MARK: Validation against the models (§6.4)

  /// Every difference between `schema` and the database, warnings included. Reads only.
  static func differences(
    between schema: Schema,
    and db: Database,
    includingViews: Bool
  ) async throws -> [SchemaDifference] {
    var differences: [SchemaDifference] = []
    let list = try await db.cached { try await db.tableList() }.filter { SQLName.equal($0.schema, "main") }
    // Tables, virtual tables included; views and shadow tables are told apart by type.
    let tables = list.filter { $0.type == "table" || $0.type == "virtual" }
    var claimed = Set<String>()

    for record in schema.tables {
      let model = record.schema
      if let info = tables.first(where: { SQLName.equal($0.name, model.name) }) {
        claimed.insert(SQLName.folded(info.name))
        let table = try await readTable(info, on: db)
        differences += compare(
          try ExpectedTable(model),
          with: table,
          expectedSide: "the model",
          actualSide: "the database"
        )
        differences += compareIndexes(of: model, with: table)
      } else {
        // A former name under which a table exists: a rename is pending (rule 24).
        let presentAs = model.formerNames.first { former in
          tables.contains { SQLName.equal($0.name, former) }
        }
        if let presentAs {
          claimed.insert(SQLName.folded(presentAs))
        }
        differences.append(.missingTable(model.name, presentAs: presentAs))
      }
    }
    for info in tables where !claimed.contains(SQLName.folded(info.name)) && !isInternalName(info.name) {
      differences.append(.extraTable(info.name))
    }

    guard includingViews else { return differences }
    let views = list.filter { $0.type == "view" }
    var claimedViews = Set<String>()
    for record in schema.views {
      guard let info = views.first(where: { SQLName.equal($0.name, record.tableName) }) else {
        differences.append(.missingView(record.tableName))
        continue
      }
      claimedViews.insert(SQLName.folded(info.name))
      do {
        // Reading the view's columns compiles it.
        let actual = try await db.cached { try await db.tableInfo(info.name) }.map(\.name)
        let expected = record.columnNames
        if actual.map(SQLName.folded) != expected.map(SQLName.folded) {
          differences.append(.viewColumns(view: record.tableName, expected: expected, actual: actual))
        }
      } catch let error as LoomError where error.sqlite == .error {
        differences.append(.invalidView(view: record.tableName, message: error.message))
      }
    }
    for info in views where !claimedViews.contains(SQLName.folded(info.name)) {
      differences.append(.extraView(info.name))
    }
    return differences
  }

  /// The comparisons of rules 24 and 26 for one table: options, columns, key, foreign keys,
  /// `AUTOINCREMENT`, defaults and checks.
  static func compare(
    _ expected: ExpectedTable,
    with actual: LiveTable,
    expectedSide: String,
    actualSide: String
  ) -> [SchemaDifference] {
    var differences: [SchemaDifference] = []
    let table = expected.name
    if expected.strict != actual.strict {
      differences.append(.strict(table: table, expected: expected.strict))
    }
    if expected.withoutRowID != actual.withoutRowID {
      differences.append(.withoutRowID(table: table, expected: expected.withoutRowID))
    }

    // Columns are matched by name; their order is not compared.
    let rowIDAlias = actual.rowIDAlias
    var claimed = Set<String>()
    for column in expected.columns {
      guard let found = actual.columns.first(where: { SQLName.equal($0.name, column.name) }) else {
        let presentAs = column.formerNames.first { former in
          actual.columns.contains { SQLName.equal($0.name, former) }
        }
        if let presentAs {
          claimed.insert(SQLName.folded(presentAs))
        }
        differences.append(.missingColumn(table: table, column: column.name, presentAs: presentAs))
        continue
      }
      claimed.insert(SQLName.folded(found.name))
      if SQLStorageType.strict(found.type) != column.storage {
        differences.append(
          .columnType(table: table, column: column.name, expected: column.storage, actual: found.type)
        )
      }
      let isRowIDAlias = rowIDAlias.map { SQLName.equal($0, found.name) } ?? false
      if !isRowIDAlias, found.notNull != column.notNull {
        differences.append(
          .columnNullability(table: table, column: column.name, expectedNullable: !column.notNull)
        )
      }
      let actualDefault = actual.stored.defaults[SQLName.folded(found.name)]
      if actualDefault != column.defaultSQL {
        differences.append(
          .columnDefault(table: table, column: column.name, expected: column.defaultSQL, actual: actualDefault)
        )
      }
    }
    for column in actual.columns where !claimed.contains(SQLName.folded(column.name)) {
      differences.append(.extraColumn(table: table, column: column.name))
    }

    let actualKey = actual.primaryKey
    if expected.primaryKey.map(SQLName.folded) != actualKey.map(SQLName.folded) {
      differences.append(.primaryKey(table: table, expected: expected.primaryKey, actual: actualKey))
    }
    if expected.autoincrement != actual.stored.autoincrement {
      differences.append(.autoincrement(table: table, expected: expected.autoincrement))
    }

    // Foreign keys are compared as a multiset of constraints.
    var unmatched = actual.foreignKeys
    for constraint in expected.foreignKeys {
      if let index = unmatched.firstIndex(where: { $0.key == constraint.key }) {
        unmatched.remove(at: index)
      } else {
        differences.append(.foreignKey(table: table, detail: "\(constraint.text) is missing in \(actualSide)"))
      }
    }
    for constraint in unmatched {
      differences.append(.foreignKey(table: table, detail: "\(constraint.text) is missing in \(expectedSide)"))
    }

    if expected.checks.sorted() != actual.stored.checks.sorted() {
      differences.append(.checks(table: table, expected: expected.checks, actual: actual.stored.checks))
    }
    return differences
  }

  /// Rule 25: a unique index and a `UNIQUE` constraint are interchangeable, and an index may
  /// have any name unless one of the model's names is taken by another definition.
  static func compareIndexes(of model: TableSchema, with actual: LiveTable) -> [SchemaDifference] {
    struct Expectation {
      var name: String?
      var columns: [String]
      var unique: Bool
    }
    var expectations: [Expectation] = model.indexes.map { index in
      Expectation(name: model.indexName(of: index), columns: index.columns, unique: index.unique)
    }
    expectations += model.derivedForeignKeyIndexColumns().map { columns in
      Expectation(
        name: TableSchema.defaultIndexName(table: model.name, columns: columns, unique: false),
        columns: columns,
        unique: false
      )
    }
    expectations += model.columns.filter(\.unique).map { Expectation(name: nil, columns: [$0.name], unique: true) }
    expectations += model.uniques.map { Expectation(name: nil, columns: $0, unique: true) }

    var differences: [SchemaDifference] = []
    let candidates = actual.indexes.filter { $0.origin != "pk" }
    var used = Set<Int>()
    func satisfies(_ index: LiveIndex, _ expectation: Expectation) -> Bool {
      !index.partial && !index.hasExpression && index.unique == expectation.unique
        && index.foldedColumns == expectation.columns.map(SQLName.folded)
    }
    for expectation in expectations {
      nameMatch: if let name = expectation.name,
        let position = candidates.firstIndex(where: { SQLName.equal($0.name, name) })
      {
        let found = candidates[position]
        let sameShape =
          found.unique == expectation.unique && found.foldedColumns == expectation.columns.map(SQLName.folded)
        // A partial index of the model's name, columns and uniqueness is not "other columns or
        // uniqueness": it satisfies nothing, so the expectation is looked for elsewhere and the
        // index stays an extra one.
        if sameShape, found.partial { break nameMatch }
        used.insert(position)
        if !satisfies(found, expectation) {
          let wanted =
            "(\(expectation.columns.joined(separator: ", ")))\(expectation.unique ? " unique" : " not unique")"
          differences.append(
            .indexDefinition(
              table: model.name,
              name: name,
              detail: "found \(candidates[position].text), expected \(wanted)"
            )
          )
        }
        continue
      }
      let matching = candidates.indices.filter { satisfies(candidates[$0], expectation) }
      if let position = matching.first(where: { !used.contains($0) }) ?? matching.first {
        used.insert(position)
      } else {
        differences.append(
          .missingIndex(table: model.name, columns: expectation.columns, unique: expectation.unique)
        )
      }
    }
    for position in candidates.indices where !used.contains(position) {
      differences.append(.extraIndex(table: model.name, name: candidates[position].name))
    }
    return differences
  }

  // MARK: The strict comparison (§6.16 rule 56)

  /// Every difference between two databases, with `fresh` as "expected". Nothing is a warning
  /// to the caller and nothing is interchangeable.
  static func strictDifferences(
    expected fresh: Database,
    actual replayed: Database
  ) async throws -> [SchemaDifference] {
    var differences: [SchemaDifference] = []

    func tables(of db: Database) async throws -> [Database.TableInfo] {
      try await db.tableList().filter { info in
        SQLName.equal(info.schema, "main") && info.type != "view"
          && !SQLName.folded(info.name).hasPrefix("sqlite_")
      }
    }
    let expectedTables = try await tables(of: fresh)
    let actualTables = try await tables(of: replayed)

    for info in expectedTables {
      guard let other = actualTables.first(where: { SQLName.equal($0.name, info.name) }) else {
        differences.append(.missingTable(info.name, presentAs: nil))
        continue
      }
      switch info.type {
      case "shadow":
        // Created by the module from the virtual table's text; compared by name only.
        break
      case "virtual":
        let expected = SQLText.normalized(try await storedSQL(type: "table", name: info.name, on: fresh) ?? "")
        let actual = SQLText.normalized(try await storedSQL(type: "table", name: other.name, on: replayed) ?? "")
        if expected != actual {
          differences.append(.virtualTable(table: info.name, expected: expected, actual: actual))
        }
      default:
        let expected = try await readTable(info, on: fresh, includingIndexSQL: true)
        let actual = try await readTable(other, on: replayed, includingIndexSQL: true)
        differences += compare(
          ExpectedTable(expected),
          with: actual,
          expectedSide: "the fresh database",
          actualSide: "the replayed database"
        )
        differences += strictIndexDifferences(expected: expected, actual: actual)
      }
    }
    for info in actualTables where !expectedTables.contains(where: { SQLName.equal($0.name, info.name) }) {
      differences.append(.extraTable(info.name))
    }

    // Triggers: the same names per table and the same normalised text.
    func triggers(of db: Database) async throws -> [(name: String, table: String, sql: String)] {
      try await db.query(
        raw: #"SELECT "name", "tbl_name", "sql" FROM "sqlite_schema" WHERE "type" = 'trigger' ORDER BY "rowid""#
      ) { stmt, index, _ in
        (
          try String.column(of: stmt, at: &index),
          try String.column(of: stmt, at: &index),
          SQLText.normalized(try String?.column(of: stmt, at: &index) ?? "")
        )
      }
    }
    let expectedTriggers = try await triggers(of: fresh)
    let actualTriggers = try await triggers(of: replayed)
    for trigger in expectedTriggers {
      let other = actualTriggers.first {
        SQLName.equal($0.name, trigger.name) && SQLName.equal($0.table, trigger.table)
      }
      if let other {
        if other.sql != trigger.sql {
          differences.append(
            .trigger(table: trigger.table, name: trigger.name, detail: "the text differs in the replayed database")
          )
        }
      } else {
        differences.append(
          .trigger(table: trigger.table, name: trigger.name, detail: "missing from the replayed database")
        )
      }
    }
    for trigger in actualTriggers
    where !expectedTriggers.contains(where: {
      SQLName.equal($0.name, trigger.name) && SQLName.equal($0.table, trigger.table)
    }) {
      differences.append(
        .trigger(table: trigger.table, name: trigger.name, detail: "exists in the replayed database only")
      )
    }

    // Views: the same names and the same stored text.
    let expectedViews = try await Migrator.readViews(fresh).views
    let actualViews = try await Migrator.readViews(replayed).views
    for view in expectedViews {
      guard let other = actualViews.first(where: { SQLName.equal($0.name, view.name) }) else {
        differences.append(.missingView(view.name))
        continue
      }
      if other.sql != view.sql {
        differences.append(
          .invalidView(view: view.name, message: "the stored definition differs from the fresh install's")
        )
      }
    }
    for view in actualViews where !expectedViews.contains(where: { SQLName.equal($0.name, view.name) }) {
      differences.append(.extraView(view.name))
    }
    return differences
  }

  /// Indexes of origin `c` by name, uniqueness rules of origin `u` by their columns.
  private static func strictIndexDifferences(expected: LiveTable, actual: LiveTable) -> [SchemaDifference] {
    var differences: [SchemaDifference] = []
    let table = expected.name
    let expectedCreated = expected.indexes.filter { $0.origin == "c" }
    let actualCreated = actual.indexes.filter { $0.origin == "c" }
    for index in expectedCreated {
      guard let other = actualCreated.first(where: { SQLName.equal($0.name, index.name) }) else {
        differences.append(
          .missingIndex(table: table, columns: index.columns.map { $0 ?? "<expression>" }, unique: index.unique)
        )
        continue
      }
      var changed: [String] = []
      if other.foldedColumns != index.foldedColumns || other.hasExpression != index.hasExpression {
        changed.append("columns: found \(other.text), expected \(index.text)")
      }
      if other.unique != index.unique {
        changed.append("uniqueness: found \(other.text), expected \(index.text)")
      }
      let comparesText = index.partial || index.hasExpression || other.partial || other.hasExpression
      if comparesText, SQLText.normalized(index.sql ?? "") != SQLText.normalized(other.sql ?? "") {
        changed.append(
          "definition: found \(SQLText.normalized(other.sql ?? "")), "
            + "expected \(SQLText.normalized(index.sql ?? ""))"
        )
      }
      if !changed.isEmpty {
        differences.append(
          .indexDefinition(table: table, name: index.name, detail: changed.joined(separator: "; "))
        )
      }
    }
    for index in actualCreated where !expectedCreated.contains(where: { SQLName.equal($0.name, index.name) }) {
      differences.append(.extraIndex(table: table, name: index.name))
    }

    var unmatched = actual.indexes.filter { $0.origin == "u" }
    for rule in expected.indexes where rule.origin == "u" {
      if let position = unmatched.firstIndex(where: { $0.foldedColumns == rule.foldedColumns }) {
        unmatched.remove(at: position)
      } else {
        differences.append(.missingIndex(table: table, columns: rule.columns.compactMap { $0 }, unique: true))
      }
    }
    for rule in unmatched {
      differences.append(.extraIndex(table: table, name: rule.name))
    }
    return differences
  }
}

// MARK: - Entry points for `LoomTesting`

extension Migrator {
  /// The strict comparison of `09` §6.16 rule 56, with `fresh` as "expected".
  @DatabaseActor
  package static func _strictSchemaDifferences(
    expected fresh: Database,
    actual replayed: Database
  ) async throws -> [SchemaDifference] {
    try await SchemaComparison.strictDifferences(expected: fresh, actual: replayed)
  }

  /// Applies the next `count` migrations that the log does not hold, or all of them, each with
  /// the step of `migrate` and nothing else; with `replacingViews`, the view step follows
  /// (`09` §6.16 rules 53 to 55). No fresh-install path, no `seed`, no validation.
  @DatabaseActor
  package func _applyPending(_ count: Int?, replacingViews: Bool, to db: Database) async throws {
    let outcome = await performRun(on: db) { run in
      while true {
        guard case .managed(let log) = try await Self.classify(run.db).state else {
          throw LoomORMError.unmanagedDatabase
        }
        let pending = try pendingMigrations(after: log)
        let range = pending.lowerBound..<min(pending.upperBound, pending.lowerBound + (count ?? pending.count))
        if try await apply(range, run: run, comparingWithSchema: false) == .restart { continue }
        if replacingViews, try await replaceViews(run) == .restart { continue }
        return
      }
    }
    if let error = outcome.error {
      throw error
    }
  }

  /// Creates the log with its baseline row and records the first `count` migrations as
  /// applied, without running them.
  @DatabaseActor
  package func _recordApplied(_ count: Int, on db: Database) async throws {
    precondition(count <= migrations.count, "count must not exceed migrations.count")
    let now = Date().timeIntervalSince1970
    try await db.transaction(kind: .exclusive) { db in
      try await db.exec(raw: Self.createLogSQL)
      try await db.exec(raw: Self.insertBaselineSQL, binding: now)
      for (position, migration) in migrations.prefix(count).enumerated() {
        try await db.exec(raw: Self.insertLogSQL, binding: migration.name, position, now)
      }
      try await db.setUserVersion(Int32(count))
    }
  }
}
