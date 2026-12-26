import Foundation
import LoomCore
import os

/// Loom's warnings (`11-errors.md` §6.10): DEBUG only, through `os.Logger(subsystem: "Loom")`,
/// and through LoomCore's `breakOnWarning()` so that one symbolic breakpoint stops on the
/// warnings of both libraries. A warning never holds a statement, a bound value or a row.
enum LoomLog {
  private static let logger = Logger(subsystem: "Loom", category: "database")

  /// Test seam: when set for the current task, warnings go here instead of to the log.
  @TaskLocal static var sink: (@Sendable (String) -> Void)?

  static func warning(_ message: @autoclosure () -> String) {
    #if DEBUG
    let text = message()
    if let sink {
      sink(text)
      return
    }
    logger.warning("\(text, privacy: .public)")
    breakOnWarning()
    #endif
  }

  /// The text a warning prints for an error (`11` §6.10): the description of a `LoomError` or a
  /// `LoomORMError`, and the type name of any other error. A foreign error is never
  /// interpolated whole.
  static func text(of error: any Error) -> String {
    if let error = error as? LoomORMError {
      return error.errorDescription ?? String(describing: type(of: error))
    }
    if let error = error as? LoomError {
      return error.description
    }
    return String(describing: type(of: error))
  }
}
