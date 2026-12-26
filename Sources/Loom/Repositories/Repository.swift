import LoomCore

/// An object that performs operations on one entity type against one database.
///
/// Conform with `@Repository(T.self)`. Capabilities are added by the constrained extensions
/// below, so a repository for a view has no `insert`, and a repository for a table without a
/// primary key has no `find`.
public protocol Repository<Entity>: Sendable {
  /// The record type this repository works on.
  associatedtype Entity: Record
  /// The database every method of the repository runs on.
  var database: Database { get }
}

// MARK: Named capability protocols

/// A repository whose entity has a primary key. No requirements beyond `Repository`.
public protocol IdentifiedRepository<Entity>: Repository where Entity: Identified {}

/// A repository whose entity is a table (insertable).
public protocol WritableRepository<Entity>: Repository where Entity: TableRecord {}

/// A repository whose entity is a table with a primary key (fully writable).
public protocol WritableIdentifiedRepository<Entity>: IdentifiedRepository, WritableRepository
where Entity: IdentifiedTableRecord {}

/// Documentation grouping for the observation and live-object methods. Every `Repository`
/// qualifies; adopting it states intent.
public protocol ObservableRepository<Entity>: Repository {}

// MARK: Every record

extension Repository {
  /// A query over every row, bound to `database`. The starting point for custom queries.
  public func all() -> Query<Entity, Entity> { database.from(Entity.self) }

  /// Every row, relationships loaded. Equivalent to `all().fetch()`.
  public func fetchAll() async throws -> [Entity] {
    try await all().fetch()
  }

  /// The number of rows in the table or view. Equivalent to `all().fetchCount()`, which for a
  /// query without clauses is `SELECT COUNT(*) FROM "t"`.
  public func count() async throws -> Int {
    try await all().fetchCount()
  }

  /// Observes `all()`, suppressing emissions equal to the last one.
  public func observeAll() -> ValueObservation<[Entity]> {
    all().observe(on: database)
  }

  /// Observes a query over `Entity`, delivering every refetch. The query is executed on
  /// `database` regardless of its own binding. Any query whose `From` is `Entity` is accepted,
  /// joined or projected.
  public func observe<Row>(_ query: some QueryProtocol<Entity, Row>) -> ValueObservation<[Row]> {
    query.observe(on: database)
  }

  /// Observes a query over `Entity`, suppressing emissions whose rows equal the last delivered
  /// rows. Chosen by the compiler whenever `Row` is `Equatable`.
  public func observe<Row: Equatable>(_ query: some QueryProtocol<Entity, Row>) -> ValueObservation<[Row]> {
    query.observe(on: database)
  }
}

// MARK: Identified records

extension Repository where Entity: Identified {
  /// The row with `id`, relationships loaded, or `nil`.
  public func find(_ id: Entity.ID) async throws -> Entity? {
    try await database.find(Entity.self, id: id)
  }

  /// The row with `id`; throws `LoomORMError.notFound` when absent.
  public func require(_ id: Entity.ID) async throws -> Entity {
    try await database.require(Entity.self, id: id)
  }

  /// Whether a row with `id` exists. Runs `existsByIDSQL`.
  public func exists(_ id: Entity.ID) async throws -> Bool {
    try await database.exists(Entity.self, id: id)
  }

  /// Rows for `ids` in input order, missing ids skipped.
  public func find(ids: some Collection<Entity.ID> & Sendable) async throws -> [Entity] {
    try await database.find(Entity.self, ids: ids)
  }

  /// Observes one row by key; emits `nil` while no row has it. Row-precise where the key is the
  /// rowid and no relationship of the entity reads the entity's own table; table-level
  /// otherwise.
  public func observe(_ id: Entity.ID) -> ValueObservation<Entity?> {
    database.observe(Entity.self, id: id)
  }

  /// A live object for `id`, or `nil` when no row exists.
  @MainActor
  public func live(_ id: Entity.ID) async throws -> Live<Entity>? {
    try await database.live(Entity.self, id: id)
  }

  /// Live objects for `ids`, in input order, missing rows skipped.
  @MainActor
  public func live(ids: some Collection<Entity.ID> & Sendable) async throws -> [Live<Entity>] {
    try await database.live(Entity.self, ids: ids)
  }
}

// MARK: Table records

extension Repository where Entity: TableRecord {
  /// Inserts a draft and returns the inserted row.
  public func insert(_ draft: Entity.Draft) async throws -> Entity {
    try await database.insert(draft)
  }

  /// Inserts a full row (explicit key) and returns the inserted row.
  public func insert(_ row: Entity) async throws -> Entity {
    try await database.insert(row)
  }

  /// Inserts every draft in one immediate transaction.
  public func insert(contentsOf drafts: [Entity.Draft]) async throws -> [Entity] {
    try await database.insert(contentsOf: drafts)
  }

  /// `INSERT … ON CONFLICT DO NOTHING`; returns `nil` when a row with the same key or unique
  /// value exists. Every other constraint failure throws.
  public func insertIfAbsent(_ draft: Entity.Draft) async throws -> Entity? {
    try await database.insertIfAbsent(draft)
  }

  /// Deletes every row. Equivalent to `all().delete(allRows: true)`.
  public func deleteAll() async throws -> Int {
    try await all().delete(allRows: true)
  }
}

// MARK: Identified table records

extension Repository where Entity: IdentifiedTableRecord {
  /// Full-row update by key. Throws `.notFound` or `.staleEntity`.
  public func update(_ row: Entity) async throws -> Entity {
    try await database.update(row)
  }

  /// Partial update by key.
  public func update(_ id: Entity.ID, _ patch: Entity.Patch, expectedVersion: Int? = nil) async throws -> Entity {
    try await database.update(id, patch, expectedVersion: expectedVersion)
  }

  /// Partial update by key, building the patch in place. `build` runs in the caller's isolation
  /// before any database work, so it may read actor-isolated and non-`Sendable` state; callers
  /// never write `isolation:`.
  public func update(
    _ id: Entity.ID,
    expectedVersion: Int? = nil,
    isolation: isolated (any Actor)? = #isolation,
    _ build: (inout Entity.Patch) -> Void
  ) async throws -> Entity {
    var patch = Entity.Patch()
    build(&patch)
    return try await database.update(id, patch, expectedVersion: expectedVersion)
  }

  /// Insert or update on primary-key conflict.
  public func upsert(_ row: Entity) async throws -> Entity {
    try await database.upsert(row)
  }

  /// Alias of `upsert`.
  public func save(_ row: Entity) async throws -> Entity {
    try await database.upsert(row)
  }

  /// Deletes the row with `id`; `true` when a row was deleted.
  public func delete(_ id: Entity.ID) async throws -> Bool {
    try await database.delete(Entity.self, id: id)
  }

  /// Deletes `row` by its key.
  public func delete(_ row: Entity) async throws -> Bool {
    try await database.delete(Entity.self, id: row.id)
  }

  /// Deletes every row whose key is in `ids`; returns the count.
  public func delete(ids: some Collection<Entity.ID> & Sendable) async throws -> Int {
    try await database.delete(Entity.self, ids: ids)
  }
}
