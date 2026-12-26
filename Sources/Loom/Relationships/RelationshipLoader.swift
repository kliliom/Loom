import LoomCore

/// Eager loading of one-level relationships with select-in batches.
///
/// All entry points are `@DatabaseActor`, issue statements through `db.cached {}`, and assume
/// the caller holds the transaction that produced `rows` (every Loom fetch path does).
public enum RelationshipLoader {
  /// Maximum number of keys bound by one `IN` list.
  public static let chunkSize = 500

  /// Bucket sizes the last chunk is padded to, so each relationship produces at most ten
  /// distinct statement texts. Padding repeats the last key; duplicates in `IN` are harmless.
  public static let buckets: [Int] = [1, 2, 4, 8, 16, 32, 64, 128, 256, 500]

  /// Fills a to-one relationship whose foreign key is non-nullable.
  ///
  /// Collects `rows[i][keyPath: foreignKey]` in order, deduplicates, runs
  /// `SELECT <C.selectList> FROM "<c>" WHERE "<c>"."<pk>" IN (…)` per chunk, indexes the
  /// result by `C.ID`, and assigns `rows[i][keyPath: into] = index[key]`. A key with no
  /// matching row (possible when `foreign_keys` was off at write time, or for a
  /// `references: .none` column) yields `nil`. `C` is any `Identified` record: a table, or a
  /// view with a key.
  @DatabaseActor
  public static func loadToOne<P: Record, C: Identified>(
    _ rows: inout [P],
    into: WritableKeyPath<P, C?>,
    foreignKey: KeyPath<P, C.ID>,
    target: C.Type,
    on db: Database
  ) async throws {
    try await loadToOne(&rows, into: into, target: target, on: db) { row in row[keyPath: foreignKey] }
  }

  /// Fills a to-one relationship whose foreign key is nullable. Parents with a `nil` key are
  /// assigned `nil` without a lookup; when every key is `nil` no statement runs.
  @DatabaseActor
  public static func loadToOne<P: Record, C: Identified>(
    _ rows: inout [P],
    into: WritableKeyPath<P, C?>,
    foreignKey: KeyPath<P, C.ID?>,
    target: C.Type,
    on db: Database
  ) async throws {
    try await loadToOne(&rows, into: into, target: target, on: db) { row in row[keyPath: foreignKey] }
  }

  /// Fills a to-many relationship.
  ///
  /// Resolves the child's foreign key to `P`, collects distinct parent IDs in order, runs
  /// `SELECT <C.selectList> FROM "<c>" WHERE "<c>"."<fk>" IN (…) ORDER BY <order>`
  /// per chunk, groups the children by the foreign-key value read through the descriptor's
  /// key path, and assigns `rows[i][keyPath: into] = groups[rows[i].id] ?? []`. `<order>` is the
  /// child's primary key (`C.schema.primaryKey`), or `"<c>"."rowid"` when the child has none.
  ///
  /// Resolution reads `C.foreignKeys`. With an `inverse`, the descriptor with that key path is
  /// used, and it must target `P`. Without one, the descriptors that target `P` are the
  /// candidates: exactly one resolves, none is `unresolvedRelationship`, several are
  /// `ambiguousRelationship`. A resolved descriptor is cached for the process; an error is not.
  /// Resolution runs before the check for empty `rows`, so it also throws for an empty array.
  ///
  /// - Parameters:
  ///   - rows: the parent rows to fill, in place.
  ///   - into: the relationship property of the parent.
  ///   - child: the child record type.
  ///   - inverse: `nil` to resolve by target type; otherwise the child's foreign-key key path
  ///     (`\Document.authorID`) when the child has several foreign keys to `P`.
  ///   - property: the Swift name of the relationship property, for error messages. The macro
  ///     passes it as a string literal.
  ///   - db: the database to read the children from.
  /// - Throws: `LoomORMError.unresolvedRelationship`, `LoomORMError.ambiguousRelationship`.
  @DatabaseActor
  public static func loadToMany<P: Identified, C: TableRecord>(
    _ rows: inout [P],
    into: WritableKeyPath<P, [C]>,
    child: C.Type,
    inverse: AnyKeyPath?,
    property: String,
    on db: Database
  ) async throws {
    // Resolution precedes the empty check, so `validate(_:on:)` finds a relationship that
    // cannot be resolved without a row.
    let foreignKey = try resolve(parent: P.self, child: C.self, inverse: inverse, property: property)
    guard !rows.isEmpty else { return }

    var seen = Set<P.ID>()
    var keys: [P.ID] = []
    for row in rows where seen.insert(row.id).inserted {
      keys.append(row.id)
    }
    assert(
      P.ID.columnCount == foreignKey.columns.count,
      "\(P.self).ID occupies \(P.ID.columnCount) column(s), the foreign key has \(foreignKey.columns.count)"
    )

    let primaryKey = C.schema.primaryKey
    let order = primaryKey.isEmpty ? ["rowid"] : primaryKey
    let keyPath = foreignKey.keyPath as AnyKeyPath
    var groups: [P.ID: [C]] = [:]
    for chunk in InListSQL.chunks(keys) {
      let sql = InListSQL.select(C.self, columns: foreignKey.columns, count: chunk.count, orderBy: order)
      let found: [C] = try await fetch(sql, keys: chunk, on: db)
      for child in found {
        // A `nil` foreign key is an empty optional here and never matches.
        if let key = child[keyPath: keyPath] as? P.ID {
          groups[key, default: []].append(child)
        }
      }
    }
    for index in rows.indices {
      rows[index][keyPath: into] = groups[rows[index].id] ?? []
    }
  }

  /// Resolves every relationship of every table in `schema` without issuing SQL.
  ///
  /// Calls `loadRelationships(into: &[], on: db)` for each table type; resolution precedes
  /// the empty check, so unresolved or ambiguous relationships throw here.
  /// `Migrator.validateSchema(_:)` calls this after comparing the tables, so such a relationship
  /// surfaces at startup and not at the first fetch.
  ///
  /// - Throws: `LoomORMError.unresolvedRelationship`, `LoomORMError.ambiguousRelationship`.
  @DatabaseActor
  public static func validate(_ schema: Schema, on db: Database) async throws {
    func resolveRelationships<T: TableRecord>(of type: T.Type) async throws {
      var rows: [T] = []
      try await T.loadRelationships(into: &rows, on: db)
    }
    for table in schema.tables {
      try await resolveRelationships(of: table)
    }
  }
}

// MARK: - Loading

extension RelationshipLoader {
  /// Both `loadToOne` forms: `key` reads the foreign key of a parent, `nil` for none.
  @DatabaseActor
  private static func loadToOne<P: Record, C: Identified>(
    _ rows: inout [P],
    into: WritableKeyPath<P, C?>,
    target: C.Type,
    on db: Database,
    key: (P) -> C.ID?
  ) async throws {
    guard !rows.isEmpty else { return }

    var seen = Set<C.ID>()
    var keys: [C.ID] = []
    for row in rows {
      if let rowKey = key(row), seen.insert(rowKey).inserted {
        keys.append(rowKey)
      }
    }
    // Every key is nil: no statement. The properties hold what `read` gave them.
    guard !keys.isEmpty else { return }
    assert(
      C.ID.columnCount == C.primaryKeyColumns.count,
      "\(C.self).ID occupies \(C.ID.columnCount) column(s), the key has \(C.primaryKeyColumns.count)"
    )

    var index: [C.ID: C] = [:]
    index.reserveCapacity(keys.count)
    for chunk in InListSQL.chunks(keys) {
      let sql = InListSQL.select(C.self, columns: C.primaryKeyColumns, count: chunk.count)
      let found: [C] = try await fetch(sql, keys: chunk, on: db)
      for child in found {
        // A view may yield several rows per key; the first one SQLite produced is kept.
        if index[child.id] == nil {
          index[child.id] = child
        }
      }
    }
    for position in rows.indices {
      rows[position][keyPath: into] = key(rows[position]).flatMap { index[$0] }
    }
  }

  /// Runs one batch: binds every key of `keys` and decodes the rows with `C.read`.
  @DatabaseActor
  private static func fetch<C: Record, Key: EntityIdentifier>(
    _ sql: String,
    keys: [Key],
    on db: Database
  ) async throws -> [C] {
    try await db.cached {
      try await db.query(
        raw: sql,
        binder: { stmt, index in
          for key in keys {
            try key.bind(to: stmt, at: &index)
          }
        },
        stepper: { stmt, index, _ in
          try C.read(from: stmt, startingAt: &index)
        }
      )
    }
  }
}

// MARK: - Inverse resolution

extension RelationshipLoader {
  private struct ResolutionKey: Hashable {
    var parent: ObjectIdentifier
    var child: ObjectIdentifier
    var inverse: AnyKeyPath?
  }

  /// Resolved descriptors per `(Parent, Child, inverse)`. Process-wide: types are the key, not
  /// databases. Errors are not cached, so a startup validation failure and a later fetch report
  /// the same problem (§6.3 rule 3).
  @DatabaseActor private static var resolved: [ResolutionKey: ForeignKeyDescriptor] = [:]

  /// The number of resolutions that read a child's `foreignKeys`, which is the number of cache
  /// misses. Tests read it to pin that a triple is resolved once.
  @DatabaseActor static var resolutionCount = 0

  /// The foreign key of `C` that a to-many property of `P` loads through (§6.3 rule 2).
  @DatabaseActor
  static func resolve<P: Identified, C: TableRecord>(
    parent: P.Type,
    child: C.Type,
    inverse: AnyKeyPath?,
    property: String
  ) throws -> ForeignKeyDescriptor {
    let key = ResolutionKey(parent: ObjectIdentifier(P.self), child: ObjectIdentifier(C.self), inverse: inverse)
    if let descriptor = resolved[key] {
      return descriptor
    }
    resolutionCount += 1

    func targetsParent(_ descriptor: ForeignKeyDescriptor) -> Bool {
      ObjectIdentifier(descriptor.target) == ObjectIdentifier(P.self)
    }
    let descriptor: ForeignKeyDescriptor
    if let inverse {
      let named = C.foreignKeys.first { ($0.keyPath as AnyKeyPath) == inverse }
      guard let named, targetsParent(named) else {
        throw LoomORMError.unresolvedRelationship(parent: P.tableName, property: property)
      }
      descriptor = named
    } else {
      let candidates = C.foreignKeys.filter(targetsParent)
      guard let first = candidates.first else {
        throw LoomORMError.unresolvedRelationship(parent: P.tableName, property: property)
      }
      guard candidates.count == 1 else {
        throw LoomORMError.ambiguousRelationship(
          parent: P.tableName,
          property: property,
          candidates: candidates.flatMap(\.columns)
        )
      }
      descriptor = first
    }
    resolved[key] = descriptor
    return descriptor
  }
}
