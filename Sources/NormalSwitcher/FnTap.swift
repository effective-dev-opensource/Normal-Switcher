/// A tap has a destination fixed at key-down, never a second relative toggle.
struct FnTap {
    private var held = false
    private var pressedAt: UInt64 = 0
    private var chord = false
    private var destination: String?

    mutating func down(destination: String?, withModifiers: Bool, timestamp: UInt64 = 0) {
        // Quartz timestamps are nanoseconds. Ignore duplicate edges, but recover
        // from a dropped release on the next distinct physical press.
        if held && (timestamp <= pressedAt || timestamp - pressedAt < 30_000_000) { return }
        pressedAt = timestamp
        held = true
        chord = withModifiers
        self.destination = destination
    }

    mutating func usedInChord() { if held { chord = true } }

    mutating func up() -> String? {
        let result = held && !chord ? destination : nil
        self = FnTap()
        return result
    }

    mutating func cancel() { self = FnTap() }
}
