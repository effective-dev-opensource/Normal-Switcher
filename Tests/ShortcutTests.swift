import AppKit
import Carbon

@MainActor
private final class TestLayouts: LayoutSwitching {
    var current = "en"
    var available = true
    var attempts: [String] = []
    var failures = 0
    func destination() -> String? { available ? (current == "en" ? "ru" : "en") : nil }
    func selectedID() -> String? { current }
    func choose(_ id: String) -> Bool {
        attempts.append(id)
        if failures > 0 { failures -= 1; return false }
        current = id
        return true
    }
}

@MainActor
enum ShortcutTests {
    static func run() async throws {
        let layouts = TestLayouts()
        let listener = FnListener(catalog: layouts)
        let fn = CGEventFlags.maskSecondaryFn
        var time: UInt64 = 0
        @discardableResult
        func send(_ type: CGEventType, _ key: Int, _ flags: CGEventFlags = [],
                  repeating: Bool = false, after: UInt64 = 50_000_000) -> Bool {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: type != .keyUp)!
            event.flags = flags
            event.setIntegerValueField(.keyboardEventAutorepeat, value: repeating ? 1 : 0)
            time += after
            event.timestamp = time
            return listener.consume(type, event)
        }
        func pressFn() {
            precondition(!send(.flagsChanged, kVK_Function, fn))
            precondition(!send(.flagsChanged, kVK_Function))
        }
        func controlSpace() {
            precondition(send(.keyDown, kVK_Space, .maskControl))
            precondition(send(.keyDown, kVK_Space, .maskControl, repeating: true))
            precondition(send(.keyUp, kVK_Space))
            precondition(!send(.keyUp, kVK_Space))
        }

        for extra: CGEventFlags in [.maskShift, .maskCommand, .maskAlternate, fn] {
            precondition(!send(.keyDown, kVK_Space, [.maskControl, extra]))
            precondition(!send(.keyUp, kVK_Space))
        }
        precondition(!send(.keyDown, kVK_Space))
        precondition(!send(.keyDown, kVK_Space, .maskControl, repeating: true))
        layouts.available = false
        precondition(!send(.keyDown, kVK_Space, .maskControl))
        pressFn()
        layouts.available = true
        send(.flagsChanged, kVK_Function, fn)
        send(.keyDown, kVK_Delete, fn)
        send(.flagsChanged, kVK_Function)
        send(.flagsChanged, kVK_Function, [.maskControl, fn])
        send(.flagsChanged, kVK_Function, fn, after: 200_000)
        send(.flagsChanged, kVK_Function)
        precondition(layouts.attempts.isEmpty)
        send(.flagsChanged, kVK_Function, [.maskShift, fn])
        pressFn() // lost up after chord
        precondition(layouts.attempts == ["ru"])
        send(.flagsChanged, kVK_Function, fn)
        send(.tapDisabledByTimeout, 0)
        send(.flagsChanged, kVK_Function)
        precondition(layouts.attempts == ["ru"])
        controlSpace()
        precondition(layouts.current == "en" && layouts.attempts.count == 2)
        layouts.failures = 1
        pressFn()
        try await Task.sleep(for: .milliseconds(180))
        precondition(layouts.attempts.suffix(2) == ["ru", "ru"] && layouts.current == "ru")
        layouts.failures = 1
        controlSpace()
        layouts.current = "de"
        try await Task.sleep(for: .milliseconds(180))
        precondition(layouts.current == "de" && layouts.attempts.count == 5)
        layouts.failures = 1
        pressFn()
        listener.stop()
        try await Task.sleep(for: .milliseconds(180))
        precondition(layouts.attempts.count == 6 && layouts.current == "de")
        if AXIsProcessTrusted() {
            // No event injection or layout changes. Exercise native setup and teardown.
            layouts.available = false
            precondition(listener.start() && listener.isListening)
            precondition(listener.start())
            listener.stop()
            listener.stop()
            precondition(!listener.isListening)
            print("PASS: native event tap start and teardown")
        }
        print("PASS: synthetic Quartz Fn and Ctrl-Space, repeats, chords, missing release, timeout, retry, external change and stop")
    }
}
