import LoomCore

/// The one Loom service that opts in to LoomCore's change tracking (`07-observation.md` §3.4).
///
/// Created with the first observer or live object of a database; owns the only change buffer
/// and the polling task. Row changes are buffered once per database, however many consumers
/// exist. The hook methods run inside the statement that triggered them and never execute SQL
/// (Requirement 19).
final class ChangeTracker: Database.Service {
  override class var usesChangeTracking: Bool { true }

  private(set) var buffer = ChangeBuffer()
  private var consumers: [any ChangeConsumer] = []
  /// The running polling task. Set by `activityChanged()`; cleared by the task itself, in the
  /// actor step in which it decides to end, and by `shutdown()` (§6.8 rule 32).
  private var pollingTask: Task<Void, Never>?
  /// `nil` while polling is stopped and until its first reading after a start.
  private var lastDataVersion: Int64?
  /// Virtual table → its shadow tables, for the virtual tables `main` had when the table list
  /// was last read (§6.13).
  private var shadowTables: [String: Set<String>] = [:]
  /// A name with its ASCII letters in lower case → the name as the schema spells it, for
  /// every table and view that reading listed. A region name it did not list maps to itself.
  private var classifiedTables: [String: String] = [:]

  /// Test support: the number of row changes recorded into the buffer so far.
  private(set) var recordedRowChanges = 0

  /// `true` while a polling task exists. Test support.
  var isPolling: Bool { pollingTask != nil }

  func add(_ consumer: any ChangeConsumer) {
    consumers.append(consumer)
  }

  // MARK: Regions and names

  /// `region` with every name in the schema's spelling (§6.14 rule 54), plus a whole-table
  /// entry for every shadow table of each virtual table it names (§6.13 rule 52). Reads
  /// `tableList(schema: "main")` first when `region` names a table that is not classified yet.
  /// Consumers call it inside the fetch's transaction, after `recordingReadRegion` returned.
  func complete(_ region: DatabaseRegion, on database: Database) async throws -> DatabaseRegion {
    if region.tables.keys.contains(where: { classifiedTables[SQLName.folded($0)] == nil }) {
      try await classify(namesOf: region, on: database)
    }
    var completed = DatabaseRegion()
    for (name, columns) in region.tables {
      let canonical = classifiedTables[SQLName.folded(name)] ?? name
      completed.formUnion(DatabaseRegion(tables: [canonical: columns]))
      for shadow in shadowTables[canonical] ?? [] {
        completed.formUnion(DatabaseRegion(tables: [shadow: []]))
      }
    }
    return completed
  }

  /// `table` as the schema spells it, by the classification read last; `table` itself when
  /// that reading did not list it. Does not touch the database.
  func canonicalName(_ table: String) -> String {
    classifiedTables[SQLName.folded(table)] ?? table
  }

  /// Reads the table list and replaces the classification as a whole (§6.13 rule 53).
  private func classify(namesOf region: DatabaseRegion, on database: Database) async throws {
    let list = try await database.tableList(schema: "main")
    var classified: [String: String] = [:]
    var virtualTables: [String: String] = [:]
    for info in list {
      let folded = SQLName.folded(info.name)
      classified[folded] = info.name
      if info.type == "virtual" {
        virtualTables[folded] = info.name
      }
    }
    var shadows: [String: Set<String>] = [:]
    for info in list where info.type == "shadow" {
      // The owner is the name up to the last underscore, which is the rule SQLite applies
      // when it marks a table as shadow.
      guard let underscore = info.name.lastIndex(of: "_"),
        let owner = virtualTables[SQLName.folded(String(info.name[..<underscore]))]
      else {
        continue
      }
      shadows[owner, default: []].insert(info.name)
    }
    // Names the list does not hold (table-valued functions) cause no further read.
    for name in region.tables.keys {
      let folded = SQLName.folded(name)
      if classified[folded] == nil {
        classified[folded] = name
      }
    }
    classifiedTables = classified
    shadowTables = shadows
  }

  // MARK: Delivery

  /// Delivers `changes` to every consumer, in registration order. `notifyChanges` and polling
  /// land here.
  func report(_ changes: CommittedChanges) {
    for consumer in consumers {
      consumer.databaseDidChange(changes)
    }
  }

  // MARK: Hooks

  override func rowDidChange(_ change: Database.RowChange) {
    guard change.database == "main" else {
      return
    }
    recordedRowChanges &+= 1
    buffer.record(table: change.table, rowID: change.rowID)
  }

  override func connectionWillCommit() {
    let changes = buffer.takeAll()
    if !changes.isEmpty {
      report(changes)
    }
  }

  override func connectionDidRollback() {
    buffer.reset()
  }

  // A callback whose depth does not fit the frames is an ordinary event (§6.2 rule 8): the
  // tracker may have been created inside a nested scope, or a scope was lost. Collapsing
  // over-notifies and never under-notifies.

  override func savepointDidBegin(depth: Int) {
    guard depth == buffer.frames.count + 1 else {
      buffer.collapse()
      return
    }
    buffer.push()
  }

  override func savepointDidRelease(depth: Int) {
    guard depth == buffer.frames.count, depth > 1 else {
      buffer.collapse()
      return
    }
    buffer.mergeTop()
  }

  override func savepointDidRollback(depth: Int) {
    guard depth == buffer.frames.count, depth > 1 else {
      buffer.collapse()
      return
    }
    buffer.dropTop()
  }

  override func shutdown() {
    pollingTask?.cancel()
    pollingTask = nil
    lastDataVersion = nil
    consumers = []
  }

  // MARK: Polling

  /// Starts the polling task when none is running, a consumer is active and
  /// `pollExternalChanges` is set. Synchronous. Consumers call it when they become active.
  func activityChanged() {
    guard pollingTask == nil,
      let interval = database?.configuration?.pollExternalChanges,
      consumers.contains(where: { $0.isActive })
    else {
      return
    }
    // Detached: the task must not inherit the task-locals of whatever code made a consumer
    // active (§6.1 rule 4). It holds the tracker weakly and the database for one tick (§6.15).
    pollingTask = Task.detached(priority: .utility) { [weak self] in
      while true {
        guard await ChangeTracker.tick(self) else {
          return
        }
        do {
          try await Task.sleep(for: interval)
        } catch {
          return
        }
      }
    }
  }

  /// One polling tick. Returns `false` when the task has to end.
  private static func tick(_ tracker: ChangeTracker?) async -> Bool {
    // One synchronous step decides whether polling goes on and, if not, clears the task, so
    // that polling cannot stop under a consumer that has just become active.
    if Task.isCancelled {
      return false
    }
    guard let tracker, let database = tracker.database, tracker.consumers.contains(where: { $0.isActive }) else {
      tracker?.pollingTask = nil
      tracker?.lastDataVersion = nil
      return false
    }
    await ObservationTestGate.pass(.pollingReading, database)
    do {
      let version = try await database.getDataVersion()
      // The first reading after a start has nothing to be compared with and is reported.
      if tracker.lastDataVersion != version {
        tracker.lastDataVersion = version
        tracker.report(CommittedChanges(everything: true))
      }
    } catch {
      if error is CancellationError || isDatabaseClosed(error) {
        return false
      }
      // Anything else, `.busy` above all, is skipped: `lastDataVersion` is unchanged, so a
      // later tick sees the change.
    }
    return true
  }
}

/// `true` for `LoomError.core(.databaseClosed)`.
func isDatabaseClosed(_ error: any Error) -> Bool {
  (error as? LoomError)?.core == .databaseClosed
}
