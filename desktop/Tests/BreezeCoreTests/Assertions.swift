import Foundation
import Testing
@testable import BreezeCore
func expectEqual<T: Equatable>(_ a: T, _ b: T) { #expect(a == b) }
func expectEqual(_ a: Double, _ b: Double, accuracy: Double) { #expect(abs(a-b) <= accuracy) }
func expectNotEqual<T: Equatable>(_ a: T, _ b: T) { #expect(a != b) }
func expectGreater<T: Comparable>(_ a: T, _ b: T) { #expect(a > b) }
func expectLessEqual<T: Comparable>(_ a: T, _ b: T) { #expect(a <= b) }
func expectTrue(_ value: Bool) { #expect(value) }
func expectFalse(_ value: Bool) { #expect(!value) }
func expectNil<T>(_ value: T?) { #expect(value == nil) }
func expectNotNil<T>(_ value: T?) { #expect(value != nil) }
func expectThrows<T>(_ expression: @autoclosure () throws -> T) {
    do { _ = try expression(); Issue.record("Expected an error") } catch { }
}
func expectNoThrow<T>(_ expression: @autoclosure () throws -> T) {
    do { _ = try expression() } catch { Issue.record("Unexpected error: \(error)") }
}
func failTest(_ message: String = "Unexpected success") { Issue.record(Comment(rawValue: message)) }
func unwrap<T>(_ value: T?) throws -> T {
    guard let value else { Issue.record("Missing required test value"); throw BreezeError.message("Missing test value") }
    return value
}
