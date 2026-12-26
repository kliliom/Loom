import LoomCore

/// Rows of one table changed by a transaction (`07-observation.md` §3.4).
enum ChangedRows: Sendable, Equatable {
  /// These rowids; never more than `ChangeBuffer.rowLimit`.
  case rows(Set<Int64>)
  /// More rowids than the limit, or rows that are not known (`notifyChanges`, polling).
  case all

  /// The union of two entries: `.all` wins, sets are united and capped at the limit.
  func union(_ other: ChangedRows) -> ChangedRows {
    guard case .rows(let lhs) = self, case .rows(let rhs) = other else {
      return .all
    }
    let united = lhs.union(rhs)
    return united.count > ChangeBuffer.rowLimit ? .all : .rows(united)
  }
}

/// What one physical transaction changed.
struct CommittedChanges: Sendable {
  /// Unquoted table name, as the schema spells it (§6.14) → changed rows.
  var tables: [String: ChangedRows] = [:]
  /// Set by `data_version` polling: any table may have changed.
  var everything = false

  /// `.all` when `everything`, else `tables[table]`.
  func rows(in table: String) -> ChangedRows? {
    everything ? .all : tables[table]
  }

  var isEmpty: Bool { !everything && tables.isEmpty }
}

/// Row changes of the open physical transaction, one frame per open transaction scope.
///
/// Memory per transaction is proportional to the number of tables changed, not to the number
/// of rows: an entry holds at most `rowLimit` rowids and then collapses to `.all`
/// (Requirement 21).
struct ChangeBuffer: Sendable {
  /// Distinct rowids kept per table and frame before the entry collapses to `.all`.
  static let rowLimit = 1_000

  /// `frames[0]` belongs to the outermost scope (or the autocommit statement);
  /// `frames[d - 1]` to the savepoint at depth `d`.
  private(set) var frames: [[String: ChangedRows]] = [[:]]

  /// Records one changed row into the innermost frame.
  mutating func record(table: String, rowID: Int64) {
    let top = frames.count - 1
    switch frames[top][table] {
    case .all:
      return
    case .rows(var rows):
      // Take the set out of the dictionary before changing it, so that it is not copied.
      frames[top][table] = nil
      rows.insert(rowID)
      frames[top][table] = rows.count > Self.rowLimit ? .all : .rows(rows)
    case nil:
      frames[top][table] = .rows([rowID])
    }
  }

  /// `savepointDidBegin`.
  mutating func push() {
    frames.append([:])
  }

  /// `savepointDidRelease`: unites the top frame into its parent. Does nothing with one frame.
  mutating func mergeTop() {
    guard frames.count > 1 else {
      return
    }
    let top = frames.removeLast()
    Self.unite(top, into: &frames[frames.count - 1])
  }

  /// `savepointDidRollback`: drops the top frame. With one frame it empties it.
  mutating func dropTop() {
    guard frames.count > 1 else {
      frames = [[:]]
      return
    }
    frames.removeLast()
  }

  /// Replaces all frames by one frame that holds their union. For a callback whose depth does
  /// not fit the frames (§6.2 rule 8).
  mutating func collapse() {
    frames = [united()]
  }

  /// All frames united (`.all` wins, sets are united and capped), then reset. Called at commit.
  mutating func takeAll() -> CommittedChanges {
    let tables = united()
    reset()
    return CommittedChanges(tables: tables)
  }

  /// Rollback: one empty frame.
  mutating func reset() {
    frames = [[:]]
  }

  private func united() -> [String: ChangedRows] {
    var result = frames[0]
    for frame in frames.dropFirst() {
      Self.unite(frame, into: &result)
    }
    return result
  }

  private static func unite(_ frame: [String: ChangedRows], into target: inout [String: ChangedRows]) {
    for (table, rows) in frame {
      if let existing = target[table] {
        target[table] = existing.union(rows)
      } else {
        target[table] = rows
      }
    }
  }
}

/// Rowid restriction for one table of a region.
struct RowFilter: Sendable, Hashable {
  var table: String
  var rowIDs: Set<Int64>
}

/// Receives committed batches from `ChangeTracker`. `ObservationService` and `LiveRegistry`
/// (`08-live-objects.md`) conform. The tracker holds its consumers; a consumer stores no
/// reference to the tracker and asks for `database?.service(ChangeTracker.self)` (§6.15).
@DatabaseActor
protocol ChangeConsumer: AnyObject {
  /// Called synchronously from `connectionWillCommit`, `notifyChanges` or a polling tick.
  /// Must not touch the database; may start tasks.
  func databaseDidChange(_ changes: CommittedChanges)
  /// `true` while the consumer has something to refresh. Polling runs while any consumer is active.
  var isActive: Bool { get }
}
