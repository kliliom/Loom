import Foundation
import LoomCore
import Testing

@testable import Loom

#if canImport(SwiftUI)
import SwiftUI
#endif

/// `DatabaseConfiguration` as a value (`10-database-and-configuration.md` §11, `ConfigurationTests`).
@DatabaseActor
@Suite struct ConfigurationTests {
  /// `10` Requirement 1 and §3, field by field.
  @Test func defaultsMatchTheSpecFieldByField() {
    let configuration = DatabaseConfiguration()
    #expect(configuration.journalMode == .wal)
    #expect(configuration.synchronous == .normal)
    #expect(configuration.foreignKeys == true)
    #expect(configuration.busyTimeout == .seconds(5))
    #expect(configuration.statementCacheCapacity == 256)
    #expect(configuration.migrator == nil)
    #expect(configuration.pollExternalChanges == nil)
    #expect(configuration.readOnly == false)
  }

  /// `10` Requirement 1: a `Sendable` value with a zero-argument `init()`. Compile-time.
  @Test func isASendableValueWithAZeroArgumentInit() {
    func requireSendable<T: Sendable>(_ value: T) -> T { value }
    let make: () -> DatabaseConfiguration = DatabaseConfiguration.init
    var copy = requireSendable(make())
    // A value: changing the copy leaves a new instance at its defaults.
    copy.foreignKeys = false
    #expect(make().foreignKeys)
    #expect(!copy.foreignKeys)
  }

  #if canImport(SwiftUI)
  /// `10` Requirement 10.
  @Test func environmentValueDefaultsToNilAndReturnsWhatWasSet() async throws {
    var values = EnvironmentValues()
    #expect(values.loomDatabase == nil)
    let db = try await Database.openInMemory(configuration: DatabaseConfiguration())
    defer { db.close() }
    values.loomDatabase = db
    #expect(values.loomDatabase === db)
    values.loomDatabase = nil
    #expect(values.loomDatabase == nil)
  }
  #endif

  /// `10` §6.1 step 2.1: rounded up to whole milliseconds, clamped to `Int32.max`.
  @Test func busyTimeoutConvertsToWholeMilliseconds() {
    func milliseconds(_ duration: Duration) -> Int32 {
      var configuration = DatabaseConfiguration()
      configuration.busyTimeout = duration
      return configuration.busyTimeoutMilliseconds
    }
    #expect(milliseconds(.milliseconds(1500)) == 1500)
    #expect(milliseconds(.seconds(5)) == 5000)
    #expect(milliseconds(.zero) == 0)

    // Anything below a millisecond rounds up: a timeout that was asked for is never 0.
    #expect(milliseconds(.microseconds(1)) == 1)
    #expect(milliseconds(.nanoseconds(1)) == 1)
    #expect(milliseconds(Duration(secondsComponent: 0, attosecondsComponent: 1)) == 1)
    #expect(milliseconds(.microseconds(1500)) == 2)
    #expect(milliseconds(.milliseconds(1) + .nanoseconds(1)) == 2)
    #expect(milliseconds(.microseconds(999_999)) == 1000)

    // Overflow clamps, at the edge and far beyond it.
    #expect(milliseconds(.milliseconds(Int64(Int32.max))) == Int32.max)
    #expect(milliseconds(.milliseconds(Int64(Int32.max) - 1)) == Int32.max - 1)
    #expect(milliseconds(.milliseconds(Int64(Int32.max)) + .nanoseconds(1)) == Int32.max)
    #expect(milliseconds(.milliseconds(Int64(Int32.max) + 1)) == Int32.max)
    #expect(milliseconds(.seconds(Int64.max)) == Int32.max)
    #expect(milliseconds(Duration(secondsComponent: Int64.max, attosecondsComponent: 999_999_999_999_999_999)) == .max)
  }
}
