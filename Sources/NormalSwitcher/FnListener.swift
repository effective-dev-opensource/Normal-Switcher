import AppKit
import Carbon

@MainActor
protocol FnListening: AnyObject {
    func start() -> Bool
    func stop()
    var isListening: Bool { get }
}

@MainActor
protocol LayoutSwitching: AnyObject {
    func destination() -> String?
    func selectedID() -> String?
    func choose(_ id: String) -> Bool
}

extension LayoutCatalog: LayoutSwitching {}

@MainActor
final class FnListener: FnListening {
    private var tap = FnTap()
    private var spaceCaptured = false
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private let catalog: any LayoutSwitching
    private var retry: Task<Void, Never>?
    private static let systemDefined = NSEvent.EventType.systemDefined.rawValue

    init(catalog: any LayoutSwitching) { self.catalog = catalog }

    var isListening: Bool {
        guard let port else { return false }
        return CFMachPortIsValid(port) && CGEvent.tapIsEnabled(tap: port)
    }

    func start() -> Bool {
        guard port == nil else { return isListening }
        let mask: CGEventMask = [UInt(CGEventType.flagsChanged.rawValue), UInt(CGEventType.keyDown.rawValue),
                                 UInt(CGEventType.keyUp.rawValue), Self.systemDefined]
            .reduce(0) { $0 | (1 << $1) }
        // The source runs exclusively on the main loop. Consume Ctrl-Space before
        // macOS can handle its own shortcut, without modifying symbolic hotkeys.
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
            options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let listener = Unmanaged<FnListener>.fromOpaque(context).takeUnretainedValue()
                let swallow = MainActor.assumeIsolated { listener.consume(type, event) }
                return swallow ? nil : Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, port, 0) else {
            CFMachPortInvalidate(port)
            return false
        }
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        return isListening
    }

    func stop() {
        if let port { CFMachPortInvalidate(port) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        port = nil
        source = nil
        reset()
    }

    private func reset() {
        retry?.cancel()
        retry = nil
        spaceCaptured = false
        tap.cancel()
    }

    func consume(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            reset()
            if let port, AXIsProcessTrusted() { CGEvent.tapEnable(tap: port, enable: true) }
            return false
        }
        if type.rawValue == Self.systemDefined {
            if NSEvent(cgEvent: event)?.subtype.rawValue == 8 { tap.usedInChord() }
            return false
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let fn = flags.contains(.maskSecondaryFn)
        let modifiers = flags.intersection([.maskShift, .maskControl, .maskAlternate, .maskCommand])
        if type == .flagsChanged && key == kVK_Function {
            if fn {
                tap.down(destination: catalog.destination(), withModifiers: !modifiers.isEmpty,
                         timestamp: event.timestamp)
            } else if let id = tap.up() { switchTo(id) }
            return false
        }
        // A missing Fn-up must not poison the next standalone press.
        if !fn { tap.cancel() }
        else if type != .keyUp { tap.usedInChord() }
        guard key == kVK_Space else { return false }
        if type == .keyUp {
            defer { spaceCaptured = false }
            return spaceCaptured
        }
        guard type == .keyDown else { return false }
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return spaceCaptured }
        spaceCaptured = false
        guard !fn, modifiers == .maskControl, let id = catalog.destination() else { return false }
        spaceCaptured = true
        switchTo(id)
        return true
    }

    private func switchTo(_ id: String) {
        retry?.cancel()
        let initial = catalog.selectedID()
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard initial != id else { return }
        _ = catalog.choose(id)
        guard let initial, catalog.selectedID() != id else { return }
        // TIS can reject a selection or report success before it takes effect.
        // Never toggle relatively or override a different app/source on retry.
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            guard !Task.isCancelled, let self, self.catalog.selectedID() == initial,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == app else { return }
            _ = self.catalog.choose(id)
        }
    }
}
