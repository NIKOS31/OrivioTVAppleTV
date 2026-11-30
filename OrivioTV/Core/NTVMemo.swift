import Foundation

/// Keeps a derived value until one of its inputs changes. A view that owns the
/// remote's focus runs its body on every press, so a list it sorts or filters
/// there is rebuilt for each step. Unchanged arrays and dictionaries compare by
/// their storage, at no cost.
@MainActor final class NTVMemo<Inputs: Equatable, Value> {
    private var inputs: Inputs?
    private var value: Value?
    /// How many times the value was really computed, for tests.
    private(set) var computations = 0

    func callAsFunction(_ inputs: Inputs, _ compute: () -> Value) -> Value {
        if let value, self.inputs == inputs {
            // Equal content in new storage: keep it, so the next check is free.
            self.inputs = inputs
            return value
        }
        computations += 1
        let fresh = compute()
        self.inputs = inputs
        value = fresh
        return fresh
    }
}
