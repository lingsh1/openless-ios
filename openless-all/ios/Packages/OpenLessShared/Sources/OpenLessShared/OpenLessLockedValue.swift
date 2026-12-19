import Foundation

/// Small back-deployable synchronized value for iOS 15 targets.
public final class OpenLessLockedValue<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Value

  public init(initialValue: Value) {
    value = initialValue
  }

  @discardableResult
  public func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
    lock.lock()
    defer { lock.unlock() }
    return try body(&value)
  }
}
