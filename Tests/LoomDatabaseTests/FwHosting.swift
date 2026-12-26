#if canImport(SwiftUI) && (canImport(AppKit) || (canImport(UIKit) && !os(watchOS)))
import Foundation
@_spi(Testing) import LoomCore
import SwiftUI
import Testing

@testable import Loom

#if canImport(AppKit) && !targetEnvironment(macCatalyst)
import AppKit
#else
import UIKit
#endif

/// `FetchState` in a form that can be compared.
enum FwState: Equatable, Sendable {
  case loading
  case loaded
  case failed(String)

  init(_ state: FetchState) {
    switch state {
    case .loading: self = .loading
    case .loaded: self = .loaded
    case .failed(let error): self = .failed(String(describing: error))
    }
  }

  var isFailed: Bool {
    if case .failed = self { return true }
    return false
  }
}

/// What a test view writes to on every evaluation of `body`.
@MainActor
final class FwProbe<Value: Equatable & Sendable> {
  struct Snapshot: Equatable, Sendable {
    var value: Value
    var state: FwState
    /// The view's `id:` at that evaluation.
    var tag: String
    var onMainThread: Bool
  }

  private(set) var snapshots: [Snapshot] = []

  var count: Int { snapshots.count }
  var last: Snapshot? { snapshots.last }
  var values: [Value] { snapshots.map(\.value) }
  var states: [FwState] { snapshots.map(\.state) }

  /// `true` when the last evaluation of `body` saw exactly this.
  func shows(_ value: Value, _ state: FwState, tag: String = "") -> Bool {
    guard let last else { return false }
    return last.value == value && last.state == state && last.tag == tag
  }

  func record(_ value: Value, _ state: FetchState, tag: String = "") {
    snapshots.append(
      Snapshot(value: value, state: FwState(state), tag: tag, onMainThread: Thread.isMainThread)
    )
  }
}

/// What the root view of a host reads: assigning a member re-evaluates the root's `body`.
@MainActor
@Observable
final class FwModel {
  var database: Database?
  /// The `id:` of the hosted view, for the views that take one.
  var filter: String
  var isShown = true

  init(database: Database?, filter: String = "") {
    self.database = database
    self.filter = filter
  }
}

/// Injects the model's database and removes its content while `isShown` is `false`.
struct FwRoot<Content: View>: View {
  let model: FwModel
  @ViewBuilder let content: (FwModel) -> Content

  var body: some View {
    if model.isShown {
      content(model).loomDatabase(model.database)
    }
  }
}

/// A view hierarchy in a window that is never shown: an `NSHostingView` in an `NSWindow` on macOS, a
/// `UIHostingController` in a `UIWindow` elsewhere (`07-observation.md` §11, `FetchWrapperTests`).
///
/// Nothing draws the window in a test process. `render()` asks the hosting view to lay itself out, which is
/// what makes SwiftUI call `DynamicProperty.update()` and evaluate the invalidated bodies; `wait` and `idle`
/// call it between suspensions.
@MainActor
final class FwHost<Content: View> {
  #if canImport(AppKit) && !targetEnvironment(macCatalyst)
  private let window: NSWindow
  private let hosting: NSHostingView<Content>
  #else
  private let window: UIWindow
  private let hosting: UIHostingController<Content>
  #endif

  init(_ content: Content) {
    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    window = NSWindow(
      contentRect: NSRect(x: -20_000, y: -20_000, width: 240, height: 240),
      styleMask: [.borderless],
      backing: .buffered,
      defer: true
    )
    window.isReleasedWhenClosed = false
    hosting = NSHostingView(rootView: content)
    window.contentView = hosting
    #else
    window = UIWindow(frame: CGRect(x: -20_000, y: -20_000, width: 240, height: 240))
    hosting = UIHostingController(rootView: content)
    window.rootViewController = hosting
    window.isHidden = false
    #endif
    render()
  }

  /// Evaluates what is invalidated, synchronously.
  func render() {
    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    hosting.needsLayout = true
    hosting.layoutSubtreeIfNeeded()
    #else
    hosting.view.setNeedsLayout()
    hosting.view.layoutIfNeeded()
    #endif
  }

  /// Renders and suspends in turns until `condition` holds. Records an issue and returns `false` when it
  /// does not in time.
  @discardableResult
  func wait(
    _ what: String,
    timeout: Duration = .seconds(30),
    sourceLocation: SourceLocation = #_sourceLocation,
    until condition: @MainActor () async -> Bool
  ) async -> Bool {
    await fwWait(what, timeout: timeout, sourceLocation: sourceLocation, render: { self.render() }, until: condition)
  }

  /// Renders and suspends a number of times: room for a delivery that must not come.
  func idle(turns: Int = 25) async {
    for _ in 0..<turns {
      render()
      try? await Task.sleep(for: .milliseconds(2))
    }
    render()
  }

  /// Takes the hierarchy down: SwiftUI releases the `@State` of its views.
  func close() {
    #if canImport(AppKit) && !targetEnvironment(macCatalyst)
    window.contentView = nil
    window.close()
    #else
    window.rootViewController = nil
    window.isHidden = true
    #endif
  }
}

/// Database-side facts the wrapper suite asks for.
@DatabaseActor
enum FwSupport {
  static func observerCount(_ db: Database) -> Int {
    db.service(ObservationService.self)?.observerCount ?? 0
  }

  static func isActive(_ db: Database) -> Bool {
    db.service(ObservationService.self)?.isActive ?? false
  }

  static func yieldCount(_ db: Database) -> Int {
    db.service(ObservationService.self)?.yieldCount ?? 0
  }

  static func isTracking(_ db: Database) -> Bool {
    db.isChangeTrackingInstalled
  }

  /// The running example with users of the given names.
  static func open(users names: [String] = []) async throws -> Database {
    let db = try await ObsSupport.open()
    for name in names {
      _ = try await db.insert(User.Draft(name: name))
    }
    return db
  }
}

/// Suspends in turns until `condition` holds, calling `render` before each look. Records an issue and returns
/// `false` when it does not in time: no wait of the wrapper suite is unbounded.
@MainActor
@discardableResult
func fwWait(
  _ what: String,
  timeout: Duration = .seconds(30),
  sourceLocation: SourceLocation = #_sourceLocation,
  render: @MainActor () -> Void = {},
  until condition: @MainActor () async -> Bool
) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  while true {
    render()
    if await condition() {
      return true
    }
    if ContinuousClock.now >= deadline {
      Issue.record("timed out after \(timeout) waiting for \(what)", sourceLocation: sourceLocation)
      return false
    }
    try? await Task.sleep(for: .milliseconds(2))
  }
}

/// A flag that any isolation may set.
final class FwFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var stored = false

  var isSet: Bool { lock.withLock { stored } }
  func set() { lock.withLock { stored = true } }
}

/// Holds the host a test creates inside another isolation's closure.
@MainActor
final class FwSlot<Content: View> {
  var host: FwHost<Content>?
}

/// Blocks the calling thread until `semaphore` is signalled; `false` when that takes longer than `seconds`.
/// A synchronous function, so that an asynchronous caller keeps its actor busy for that long.
func fwBlock(until semaphore: DispatchSemaphore, seconds: Int) -> Bool {
  semaphore.wait(timeout: .now() + .seconds(seconds)) == .success
}
#endif
