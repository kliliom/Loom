#if canImport(SwiftUI) && (canImport(AppKit) || (canImport(UIKit) && !os(watchOS)))
import Foundation
@_spi(Testing) import LoomCore
import Observation
import SwiftUI
import Testing

@testable import Loom

/// `@Fetch` and `@FetchOne` in a hosted view (`07-observation.md` §11, §6.11 rules 42 to 50).
///
/// Every test hosts a view in a window that is never shown (`FwHost`) and reads what the view's `body` saw
/// from a probe. Serialized: the tests share the main actor, and one of them blocks it.
@MainActor
@Suite(.serialized) struct FetchWrapperTests {
  private func makeHost<V: View>(
    _ model: FwModel,
    @ViewBuilder _ content: @escaping (FwModel) -> V
  ) -> FwHost<FwRoot<V>> {
    FwHost(FwRoot(model: model, content: content))
  }

  // MARK: Loading and following

  @Test func reachesLoadedAndAnInsertReevaluatesBodyOnTheMainActor() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let probe = FwProbe<[String]>()
    let host = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: probe) }
    // The initializer of the host has rendered once: nothing is delivered yet.
    #expect(probe.values == [[]])
    #expect(probe.states == [.loading])

    await host.wait("the current rows") { probe.shows(["ada"], .loaded) }
    _ = try await db.insert(User.Draft(name: "bob"))
    await host.wait("the inserted row") { probe.shows(["ada", "bob"], .loaded) }

    #expect(probe.values == [[], ["ada"], ["ada", "bob"]])
    #expect(probe.states == [.loading, .loaded, .loaded])
    #expect(probe.snapshots.allSatisfy { $0.onMainThread })
    host.close()
    await db.close()
  }

  @Test func equatableRowsAreDeduplicatedAndTupleRowsAreNot() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let equatable = FwProbe<[String]>()
    let tuples = FwProbe<[String]>()
    let equatableHost = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: equatable) }
    let tupleHost = makeHost(FwModel(database: db)) { _ in FwPairsView(probe: tuples) }
    await equatableHost.wait("the rows") { equatable.shows(["ada"], .loaded) }
    await tupleHost.wait("the tuple rows") { tuples.shows(["ada"], .loaded) }
    await ObsSupport.settle(db)

    // A commit to the observed table that leaves its rows as they were.
    let yields = await FwSupport.yieldCount(db)
    let equatableCount = equatable.count
    let tupleCount = tuples.count
    try await db.write { db in
      let passing = try await db.insert(User.Draft(name: "passing"))
      _ = try await db.delete(User.self, id: passing.id)
    }
    await ObsSupport.settle(db)
    // Both refetched; only the observation that cannot compare produced a value.
    let produced = await FwSupport.yieldCount(db) - yields
    #expect(produced == 1)
    await tupleHost.wait("the tuple view's body") { tuples.count == tupleCount + 1 }
    await equatableHost.idle()
    #expect(equatable.count == equatableCount)
    #expect(tuples.count == tupleCount + 1)
    #expect(tuples.shows(["ada"], .loaded))

    // A commit that changes the rows reaches both.
    _ = try await db.insert(User.Draft(name: "bob"))
    await equatableHost.wait("the new row") { equatable.shows(["ada", "bob"], .loaded) }
    await tupleHost.wait("the new tuple row") { tuples.shows(["ada", "bob"], .loaded) }
    #expect(equatable.count == equatableCount + 1)
    #expect(tuples.count == tupleCount + 2)
    equatableHost.close()
    tupleHost.close()
    await db.close()
  }

  @Test func fetchOneByIDShowsTheRowThenNilThenTheRow() async throws {
    let db = try await FwSupport.open()
    let user = try await db.insert(User.Draft(name: "ada"))
    let file = try await db.insert(File.Draft(path: "a"))
    let row = try await db.insert(UserFile.Draft(userID: user.id, fileID: file.id, size: 7, count: 1))
    let probe = FwProbe<Int?>()
    let host = makeHost(FwModel(database: db)) { _ in FwUserFileView(id: row.id, probe: probe) }

    await host.wait("the row") { probe.shows(7, .loaded) }
    _ = try await db.delete(UserFile.self, id: row.id)
    await host.wait("nil after the delete") { probe.shows(nil, .loaded) }
    _ = try await db.insert(row)
    await host.wait("the row after the re-insert") { probe.shows(7, .loaded) }

    #expect(probe.values == [nil, 7, nil, 7])
    #expect(probe.states == [.loading, .loaded, .loaded, .loaded])
    host.close()
    await db.close()
  }

  @Test func fetchOneOfAQueryInBothBindings() async throws {
    let db = try await FwSupport.open(users: ["ada", "bob"])
    let ada = try #require(try await db.from(User.self).order(\.id).fetchOne())
    let probe = FwProbe<[String]>()
    let host = makeHost(FwModel(database: db)) { _ in FwFirstUserView(probe: probe) }
    #expect(probe.values == [[]])

    await host.wait("the first row of both") { probe.shows(["ada", "ada"], .loaded) }
    _ = try await db.delete(User.self, id: ada.id)
    await host.wait("the next row of both") { probe.shows(["bob", "bob"], .loaded) }
    host.close()
    await db.close()
  }

  // MARK: The subscription key

  @Test func changingIDResubscribesAndKeepsThePreviousRowsMeanwhile() async throws {
    let db = try await FwSupport.open(users: ["ada", "alan", "bob"])
    let probe = FwProbe<[String]>()
    let model = FwModel(database: db, filter: "a")
    let host = makeHost(model) { FwFilteredUsersView(filter: $0.filter, probe: probe) }
    await host.wait("the rows of the first id") { probe.shows(["ada", "alan"], .loaded, tag: "a") }
    await host.wait("one observer") { await FwSupport.observerCount(db) == 1 }

    // The task of the new id is held with its first element.
    let gate = ObservationTestGate.install(.wrapperDelivery, on: db)
    model.filter = "b"
    await host.wait("the task of the new id at the gate") { gate.arrivalCount >= 1 }
    // Meanwhile: the new id's view, the previous rows, loading again.
    await host.wait("the previous rows under the new id") { probe.shows(["ada", "alan"], .loading, tag: "b") }
    await host.wait("the old observer unregistered") { await FwSupport.observerCount(db) == 1 }
    #expect(!probe.values.contains(["bob"]))

    gate.open()
    await host.wait("the rows of the new id") { probe.shows(["bob"], .loaded, tag: "b") }
    #expect(probe.values.allSatisfy { $0 == [] || $0 == ["ada", "alan"] || $0 == ["bob"] })
    await host.wait("one observer") { await FwSupport.observerCount(db) == 1 }

    // The same id again subscribes nothing.
    await ObsSupport.settle(db)
    let yields = await FwSupport.yieldCount(db)
    model.isShown = true
    host.render()
    await host.idle(turns: 5)
    let unchanged = await FwSupport.yieldCount(db)
    #expect(unchanged == yields)
    host.close()
    await db.close()
  }

  @Test func missingDatabaseStaysLoadingAndSubscribesWhenOneAppears() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let probe = FwProbe<[String]>()
    let model = FwModel(database: nil)
    let host = makeHost(model) { _ in FwUsersView(probe: probe) }
    await host.idle()
    #expect(probe.count >= 1)
    #expect(probe.snapshots.allSatisfy { $0.value == [] && $0.state == .loading })
    // No observer anywhere: the one database there is has never been observed.
    let tracking = await FwSupport.isTracking(db)
    let active = await FwSupport.isActive(db)
    #expect(!tracking)
    #expect(!active)

    model.database = db
    await host.wait("the rows once a database is there") { probe.shows(["ada"], .loaded) }
    let activeNow = await FwSupport.isActive(db)
    #expect(activeNow)
    #expect(!probe.states.contains { $0.isFailed })
    host.close()
    await db.close()
  }

  @Test func replacingTheEnvironmentDatabaseResubscribesOnTheNewOne() async throws {
    let first = try await FwSupport.open(users: ["ada"])
    let second = try await FwSupport.open(users: ["bob"])
    let probe = FwProbe<[String]>()
    let model = FwModel(database: first)
    let host = makeHost(model) { _ in FwUsersView(probe: probe) }
    await host.wait("the rows of the first database") { probe.shows(["ada"], .loaded) }

    model.database = second
    await host.wait("the rows of the second database") { probe.shows(["bob"], .loaded) }
    await host.wait("the first database unobserved") { await !FwSupport.isActive(first) }
    let observers = await FwSupport.observerCount(second)
    #expect(observers == 1)

    // The first database no longer reaches the view; the second does.
    _ = try await first.insert(User.Draft(name: "alan"))
    _ = try await second.insert(User.Draft(name: "bea"))
    await host.wait("a row of the second database") { probe.shows(["bob", "bea"], .loaded) }
    #expect(!probe.values.contains(["ada", "alan"]))
    host.close()
    await first.close()
    await second.close()
  }

  // MARK: Errors

  @Test func aFetchErrorMovesToFailedAndKeepsTheLastRows() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let probe = FwProbe<[String]>()
    let host = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: probe) }
    await host.wait("the rows") { probe.shows(["ada"], .loaded) }

    // The refetch finds the column gone. A schema change is not reported, so the test reports it.
    try await db.exec(raw: #"ALTER TABLE "user" RENAME COLUMN "name" TO "renamed""#)
    await db.notifyChanges(tables: ["user"])
    await host.wait("the failure") { probe.last?.state.isFailed == true }
    #expect(probe.last?.value == ["ada"])
    #expect(probe.values == [[], ["ada"], ["ada"]])
    await host.wait("the observer gone") { await !FwSupport.isActive(db) }

    // The observation does not retry.
    try await db.exec(raw: #"ALTER TABLE "user" RENAME COLUMN "renamed" TO "name""#)
    _ = try await db.insert(User.Draft(name: "bob"))
    await host.idle()
    #expect(probe.last?.state.isFailed == true)
    #expect(probe.last?.value == ["ada"])
    host.close()
    await db.close()
  }

  // MARK: Rule 45

  @Test func startedInsideATransactionReachesLoadedAndNeverFailed() async throws {
    let db = try await FwSupport.open()
    var names: [String] = []
    for round in 0..<10 {
      let probe = FwProbe<[String]>()
      let model = FwModel(database: db)
      let slot = FwSlot<FwRoot<FwUsersView>>()
      try await db.write { db in
        _ = try await db.insert(User.Draft(name: "early-\(round)"))
        // The view's first `update()` runs here, in a task that carries the transaction's task-locals.
        await MainActor.run {
          slot.host = FwHost(FwRoot(model: model) { _ in FwUsersView(probe: probe) })
          #expect(probe.count == 1)
        }
        // A further suspension: time for the wrapper's task to reach its first `next()` in the scope.
        try await Task.sleep(for: .milliseconds(3))
        _ = try await db.insert(User.Draft(name: "late-\(round)"))
      }
      names += ["early-\(round)", "late-\(round)"]
      let host = try #require(slot.host)
      let expected = names
      await host.wait("the committed rows of round \(round)") { probe.shows(expected, .loaded) }
      #expect(!probe.states.contains { $0.isFailed })
      // The first fetch waited for the transaction: nothing but the committed rows was ever shown.
      #expect(probe.values.allSatisfy { $0 == [] || $0 == expected })
      host.close()
    }
    await fwWait("every observer gone") { await !FwSupport.isActive(db) }
    await db.close()
  }

  @Test func aReplacedSubscriptionDoesNotAssignItsRows() async throws {
    // The gate holds every wrapper task of its database, so the subscription that replaces the held one is
    // on another database: its rows can arrive while the first task is still held.
    let first = try await FwSupport.open(users: ["ada"])
    let second = try await FwSupport.open(users: ["bob"])
    let gate = ObservationTestGate.install(.wrapperDelivery, on: first)
    let probe = FwProbe<[String]>()
    let model = FwModel(database: first, filter: "a")
    let host = makeHost(model) { FwFilteredUsersView(filter: $0.filter, probe: probe) }
    await host.wait("the first task at the gate, holding its rows") { gate.arrivalCount >= 1 }
    #expect(probe.shows([], .loading, tag: "a"))

    model.filter = "b"
    model.database = second
    await host.wait("the rows of the new key") { probe.shows(["bob"], .loaded, tag: "b") }
    // The first task was cancelled, and a cancelled task that does not wait in `next()` ends nothing: its
    // observer is still registered, and goes when the task has returned from `deliver`.
    let heldObserver = await FwSupport.isActive(first)
    #expect(heldObserver)
    let count = probe.count

    gate.open()
    await host.wait("the first task ended") { await !FwSupport.isActive(first) }
    await host.idle()
    #expect(probe.count == count)
    #expect(probe.shows(["bob"], .loaded, tag: "b"))
    #expect(!probe.values.contains(["ada"]))
    host.close()
    await first.close()
    await second.close()
  }

  @Test func aReplacedSubscriptionOnTheSameDatabaseDoesNotAssignItsRows() async throws {
    let db = try await FwSupport.open(users: ["ada", "bob"])
    let gate = ObservationTestGate.install(.wrapperDelivery, on: db)
    let probe = FwProbe<[String]>()
    let model = FwModel(database: db, filter: "a")
    let host = makeHost(model) { FwFilteredUsersView(filter: $0.filter, probe: probe) }
    await host.wait("the first task at the gate") { gate.arrivalCount >= 1 }

    model.filter = "b"
    await host.wait("the second task at the gate") { gate.arrivalCount >= 2 }
    #expect(probe.shows([], .loading, tag: "b"))

    // Both go on to the main actor, in either order.
    gate.open()
    await host.wait("the rows of the new id") { probe.shows(["bob"], .loaded, tag: "b") }
    await host.wait("the first task ended") { await FwSupport.observerCount(db) == 1 }
    await host.idle()
    #expect(probe.shows(["bob"], .loaded, tag: "b"))
    #expect(!probe.values.contains(["ada"]))
    #expect(probe.states.allSatisfy { $0 == .loading || $0 == .loaded })
    host.close()
    await db.close()
  }

  @Test func callsWithAnOutdatedGenerationChangeNothing() {
    struct Failure: Error {}
    let box = FetchSubscription<[Int]>()
    #expect(box.generation == 0)
    #expect(box.deliver([1], generation: 0))
    #expect(box.value == [1])
    #expect(FwState(box.state) == .loaded)

    // A new key without an observation: the generation advances, no task starts, value and state stay.
    box.subscribe(key: AnyHashable("k1"), to: nil)
    #expect(box.generation == 1)
    #expect(box.task == nil)
    #expect(box.value == [1])
    #expect(FwState(box.state) == .loaded)
    // The same key again does nothing.
    box.subscribe(key: AnyHashable("k1"), to: nil)
    #expect(box.generation == 1)

    // Outdated calls neither assign nor invalidate.
    let invalidated = FwFlag()
    withObservationTracking {
      _ = box.value
      _ = box.state
    } onChange: {
      invalidated.set()
    }
    #expect(box.deliver([2], generation: 0) == false)
    box.fail(Failure(), generation: 0)
    box.begin(0)
    #expect(box.deliver([2], generation: 2) == false)
    box.fail(Failure(), generation: 2)
    box.begin(2)
    #expect(box.value == [1])
    #expect(FwState(box.state) == .loaded)
    #expect(!invalidated.isSet)

    // Calls with the current generation do.
    box.begin(1)
    #expect(FwState(box.state) == .loading)
    #expect(box.value == [1])
    #expect(invalidated.isSet)
    #expect(box.deliver([3], generation: 1))
    #expect(box.value == [3])
    #expect(FwState(box.state) == .loaded)
    box.fail(Failure(), generation: 1)
    #expect(FwState(box.state).isFailed)
    #expect(box.value == [3])
  }

  @Test func subscribeWritesOnlyTheIgnoredMembers() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    var subscription: FetchSubscription<[User]>? = FetchSubscription<[User]>()
    weak let released = subscription
    let invalidated = FwFlag()
    withObservationTracking {
      _ = subscription?.value
      _ = subscription?.state
    } onChange: {
      invalidated.set()
    }
    subscription?.subscribe(key: AnyHashable("k1"), to: User.all().order(\.id).observe(on: db))
    // Nothing observed is assigned by `subscribe` itself (rule 44), and `begin` leaves `.loading` alone.
    #expect(released?.generation == 1)
    #expect(released?.task != nil)
    #expect(!invalidated.isSet)
    await fwWait("the rows in the box") { released?.value?.map(\.name) == ["ada"] }
    #expect(released.map { FwState($0.state) } == .loaded)
    #expect(invalidated.isSet)
    let active = await FwSupport.isActive(db)
    #expect(active)

    // Releasing the box cancels its task, and the observer goes (rule 47). The task, waiting in `next()`,
    // does not hold the box.
    subscription = nil
    #expect(released == nil)
    await fwWait("the observer gone") { await !FwSupport.isActive(db) }
    await db.close()
  }

  // MARK: Rule 46 and closing

  @Test func removingTheDatabaseKeepsRowsAndStateAndUnregisters() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let probe = FwProbe<[String]>()
    let model = FwModel(database: db)
    let host = makeHost(model) { _ in FwUsersView(probe: probe) }
    await host.wait("the rows") { probe.shows(["ada"], .loaded) }

    model.database = nil
    await host.wait("the observer gone") { await !FwSupport.isActive(db) }
    _ = try await db.insert(User.Draft(name: "bob"))
    await ObsSupport.settle(db)
    await host.idle()
    #expect(probe.shows(["ada"], .loaded))
    #expect(probe.snapshots.dropFirst().allSatisfy { $0.value == ["ada"] && $0.state == .loaded })

    // A database again: the new task sets `.loading`, the rows stay until the new ones arrive.
    let gate = ObservationTestGate.install(.wrapperDelivery, on: db)
    model.database = db
    await host.wait("the new task at the gate") { gate.arrivalCount >= 1 }
    await host.wait("loading with the last rows") { probe.shows(["ada"], .loading) }
    gate.open()
    await host.wait("the current rows") { probe.shows(["ada", "bob"], .loaded) }
    let observers = await FwSupport.observerCount(db)
    #expect(observers == 1)
    host.close()
    await db.close()
  }

  @Test func aClosedDatabaseStaysLoadingWithAnEmptyArray() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    await db.close()
    let probe = FwProbe<[String]>()
    let host = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: probe) }
    await host.idle(turns: 50)
    #expect(probe.count >= 1)
    #expect(probe.snapshots.allSatisfy { $0.value == [] && $0.state == .loading })
    host.close()

    // The same through the box, whose task can be awaited: it ends, and nothing was assigned.
    let box = FetchSubscription<[User]>()
    box.subscribe(key: AnyHashable("k1"), to: User.all().observe(on: db))
    let task = try #require(box.task)
    let ended = FwFlag()
    Task.detached {
      await task.value
      ended.set()
    }
    await fwWait("the task of a closed database ended") { ended.isSet }
    #expect(box.value == nil)
    #expect(FwState(box.state) == .loading)
  }

  @Test func closingTheDatabaseKeepsRowsAndState() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let probe = FwProbe<[String]>()
    let host = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: probe) }
    await host.wait("the rows") { probe.shows(["ada"], .loaded) }
    let count = probe.count

    await db.close()
    await host.idle()
    #expect(probe.count == count)
    #expect(probe.shows(["ada"], .loaded))
    host.close()
  }

  // MARK: Rule 47

  @Test func removingTheViewUnregistersTheObserver() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let probe = FwProbe<[String]>()
    let model = FwModel(database: db)
    let host = makeHost(model) { _ in FwUsersView(probe: probe) }
    await host.wait("the rows") { probe.shows(["ada"], .loaded) }
    let active = await FwSupport.isActive(db)
    #expect(active)

    model.isShown = false
    await host.wait("the observer gone") { await !FwSupport.isActive(db) }
    let count = probe.count
    _ = try await db.insert(User.Draft(name: "bob"))
    await host.idle()
    #expect(probe.count == count)

    // Shown again, the view starts over: a new box, `.loading` and no rows.
    model.isShown = true
    await host.wait("the rows of the new view") { probe.shows(["ada", "bob"], .loaded) }
    #expect(Array(probe.snapshots.dropFirst(count).map(\.state).prefix(1)) == [.loading])
    #expect(Array(probe.values.dropFirst(count).prefix(1)) == [[]])
    host.close()
    await db.close()
  }

  @Test func takingTheHierarchyDownUnregistersTheObserver() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let probe = FwProbe<[String]>()
    var host: FwHost? = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: probe) }
    await host?.wait("the rows") { probe.shows(["ada"], .loaded) }

    host?.close()
    host = nil
    await fwWait("the observer gone") { await !FwSupport.isActive(db) }
    await db.close()
  }

  // MARK: Swift 6

  /// The case itself is the build: this target is compiled in Swift 6 language mode with warnings as
  /// errors, and `FwViews.swift` uses both wrappers with every initializer.
  @Test func theWrappersAreDynamicPropertiesOfTheMainActor() {
    let wrappers: [any DynamicProperty.Type] = [Fetch<User>.self, FetchOne<User>.self, Fetch<(User.ID, String)>.self]
    #expect(wrappers.count == 3)
    let state: any Sendable = FetchState.loading
    #expect(state is FetchState)
  }

  // MARK: Rule 21

  @Test func restoredRowsAreNotDeliveredToABusyMainActor() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let cy = try await db.insert(User.Draft(name: "cy"))
    let probe = FwProbe<[String]>()
    let host = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: probe) }
    await host.wait("the rows") { probe.shows(["ada", "cy"], .loaded) }
    await ObsSupport.settle(db)

    // The wrapper's task takes the rows of a commit and is held before it delivers them.
    let gate = ObservationTestGate.install(.wrapperDelivery, on: db)
    _ = try await db.update(User.self, id: cy.id) { $0.name = .set("cyd") }
    await host.wait("the wrapper's task at the gate") { gate.arrivalCount >= 1 }
    await ObsSupport.settle(db)
    let yields = await FwSupport.yieldCount(db)
    let count = probe.count
    #expect(probe.shows(["ada", "cy"], .loaded))

    // The main actor is busy from here on: this function does not suspend until `fwBlock` has returned.
    // The task leaves the gate and waits for the main actor with its rows, while two commits change the
    // rows and change them back.
    let done = DispatchSemaphore(value: 0)
    let worker = Task.detached { () -> Bool in
      defer { done.signal() }
      gate.open()
      do {
        _ = try await db.update(User.self, id: cy.id) { $0.name = .set("other") }
        await ObsSupport.settle(db)
        _ = try await db.update(User.self, id: cy.id) { $0.name = .set("cyd") }
        await ObsSupport.settle(db)
        return true
      } catch {
        return false
      }
    }
    #expect(fwBlock(until: done, seconds: 60))
    #expect(probe.count == count)
    let committed = await worker.value
    #expect(committed)
    // Both commits produced a value: the restored rows differ from the ones yielded before them.
    let produced = await FwSupport.yieldCount(db) - yields
    #expect(produced == 2)

    // A further change marks the end: whatever the task had to deliver before it has been delivered.
    _ = try await db.insert(User.Draft(name: "dee"))
    await host.wait("the last rows") { probe.shows(["ada", "cyd", "dee"], .loaded) }
    // One evaluation for the rows the task was holding and none for their return.
    #expect(Array(probe.values.dropFirst(count)) == [["ada", "cyd"], ["ada", "cyd", "dee"]])
    host.close()
    await db.close()
  }

  /// What rule 21 does not cover. The wrapper's task waits in `next()` off the main actor, so it takes the
  /// changed rows the moment they are produced, whatever the main actor is doing, and the restored rows then
  /// differ from what it returned last: both are delivered once the main actor is free. Only when the task
  /// had not read yet does the restoring commit go unseen.
  @Test func rowsRestoredWhileTheTaskWaitsInNextAreDeliveredAndEndAsTheyWere() async throws {
    let db = try await FwSupport.open(users: ["ada"])
    let cy = try await db.insert(User.Draft(name: "cy"))
    let probe = FwProbe<[String]>()
    let host = makeHost(FwModel(database: db)) { _ in FwUsersView(probe: probe) }
    await host.wait("the rows") { probe.shows(["ada", "cy"], .loaded) }
    await ObsSupport.settle(db)
    let count = probe.count

    let done = DispatchSemaphore(value: 0)
    let worker = Task.detached { () -> Bool in
      defer { done.signal() }
      do {
        _ = try await db.update(User.self, id: cy.id) { $0.name = .set("other") }
        await ObsSupport.settle(db)
        _ = try await db.update(User.self, id: cy.id) { $0.name = .set("cy") }
        await ObsSupport.settle(db)
        return true
      } catch {
        return false
      }
    }
    #expect(fwBlock(until: done, seconds: 60))
    #expect(probe.count == count)
    let committed = await worker.value
    #expect(committed)

    _ = try await db.insert(User.Draft(name: "dee"))
    await host.wait("the last rows") { probe.shows(["ada", "cy", "dee"], .loaded) }
    let between = Array(probe.values.dropFirst(count).dropLast())
    #expect(
      between == [["ada", "other"], ["ada", "cy"]] || between == [["ada", "cy"]] || between == [],
      "between: \(between)"
    )
    host.close()
    await db.close()
  }
}
#endif
