import Foundation

nonisolated(unsafe) var checks = 0
nonisolated(unsafe) var failures = 0
func expect(_ condition: Bool, _ name: String) {
    checks += 1
    if !condition { failures += 1; print("FAILED: \(name)") }
}
func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
    expect(actual == expected, "\(name): got \(actual), expected \(expected)")
}
func finish(_ name: String) {
    print("\(name): \(checks) checks, \(failures) failed")
    exit(failures == 0 ? 0 : 1)
}
