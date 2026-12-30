// Input handling adapted from Ghostty's macOS SurfaceView (MIT License,
// Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors).
import AppKit
import Carbon
import GhosttyKit

/// One libghostty surface running one command.
final class TerminalView: NSView {
    private(set) var surface: ghostty_surface_t?
    private(set) var exited = false
    var cellSize = NSSize(width: 8, height: 16)

    var onTitle: ((String) -> Void)?
    var onExit: (() -> Void)?
    var onCloseRequest: (() -> Void)?
    var onReconnect: (() -> Void)?

    private var focused = false
    private var cursor = NSCursor.iBeam
    private var markedText = NSMutableAttributedString()
    /// Non-nil while inside keyDown; collects text committed by input methods.
    private var keyTextAccumulator: [String]?
    /// Timestamp of a command/control key seen by performKeyEquivalent, so it
    /// can be recognised when AppKit sends it round again via doCommand.
    private var lastPerformKeyEvent: TimeInterval?
    private var keyUpMonitor: Any?

    static func from(_ userdata: UnsafeMutableRawPointer?) -> TerminalView {
        Unmanaged<TerminalView>.fromOpaque(userdata!).takeUnretainedValue()
    }

    init?(app: ghostty_app_t, command: String) {
        // The renderer needs non-zero bounds to start.
        super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))

        var config = ghostty_surface_config_new()
        config.userdata = Unmanaged.passUnretained(self).toOpaque()
        config.platform_tag = GHOSTTY_PLATFORM_MACOS
        config.platform = ghostty_platform_u(macos: ghostty_platform_macos_s(
            nsview: Unmanaged.passUnretained(self).toOpaque()))
        config.scale_factor = Double(NSScreen.main?.backingScaleFactor ?? 2)
        // Keep the last output on screen after ssh exits.
        config.wait_after_command = true
        surface = NSHomeDirectory().withCString { home in
            config.working_directory = home
            return command.withCString { cCommand in
                config.command = cCommand
                return ghostty_surface_new(app, &config)
            }
        }
        guard surface != nil else { return nil }
        updateTrackingAreas()

        // AppKit never delivers keyUp for command combinations.
        keyUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            guard let self, focused, event.modifierFlags.contains(.command) else { return event }
            keyUp(with: event)
            return nil
        }
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Ends the session. The view is unusable afterwards.
    func close() {
        if let keyUpMonitor { NSEvent.removeMonitor(keyUpMonitor) }
        keyUpMonitor = nil
        guard let surface else { return }
        self.surface = nil
        removeFromSuperview()
        // The block retains self: libghostty holds an unretained pointer to it.
        DispatchQueue.main.async {
            ghostty_surface_free(surface)
            _ = self
        }
    }

    func processDidExit() {
        guard !exited else { return }
        exited = true
        onExit?()
    }

    var needsCloseConfirmation: Bool {
        guard let surface, !exited else { return false }
        return ghostty_surface_needs_confirm_quit(surface)
    }

    // MARK: Focus, size and display

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        setFocused(true)
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        setFocused(false)
        return super.resignFirstResponder()
    }

    private func setFocused(_ value: Bool) {
        guard focused != value else { return }
        focused = value
        if let surface { ghostty_surface_set_focus(surface, value) }
    }

    func setVisible(_ visible: Bool) {
        if let surface { ghostty_surface_set_occlusion(surface, visible) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateSurfaceSize()
    }

    private func updateSurfaceSize() {
        guard let surface, bounds.width > 0, bounds.height > 0 else { return }
        let size = convertToBacking(bounds.size)
        ghostty_surface_set_size(surface, UInt32(size.width), UInt32(size.height))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenDidChange), name: NSWindow.didChangeScreenNotification, object: window)
        viewDidChangeBackingProperties()
        screenDidChange()
        GhosttyRuntime.shared.register(self)
        updateColorScheme()
    }

    @objc private func screenDidChange() {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        guard let surface, let id = window?.screen?.deviceDescription[key] as? UInt32 else { return }
        ghostty_surface_set_display_id(surface, id)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard let window else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contentsScale = window.backingScaleFactor
        CATransaction.commit()
        guard let surface else { return }
        ghostty_surface_set_content_scale(surface, window.backingScaleFactor, window.backingScaleFactor)
        updateSurfaceSize()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColorScheme()
    }

    /// Follows the system, not the window: the window takes its look from the theme.
    func updateColorScheme() {
        if let surface { ghostty_surface_set_color_scheme(surface, NSApp.effectiveAppearance.ghosttyScheme) }
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .inVisibleRect, .activeAlways],
            owner: self))
    }

    func setCursor(_ shape: ghostty_action_mouse_shape_e) {
        cursor = switch shape {
        case GHOSTTY_MOUSE_SHAPE_DEFAULT: .arrow
        case GHOSTTY_MOUSE_SHAPE_POINTER: .pointingHand
        case GHOSTTY_MOUSE_SHAPE_CROSSHAIR: .crosshair
        case GHOSTTY_MOUSE_SHAPE_NOT_ALLOWED: .operationNotAllowed
        case GHOSTTY_MOUSE_SHAPE_EW_RESIZE, GHOSTTY_MOUSE_SHAPE_COL_RESIZE: .resizeLeftRight
        case GHOSTTY_MOUSE_SHAPE_NS_RESIZE, GHOSTTY_MOUSE_SHAPE_ROW_RESIZE: .resizeUpDown
        default: .iBeam
        }
        cursor.set()
    }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }

    @discardableResult
    private func button(
        _ event: NSEvent, _ state: ghostty_input_mouse_state_e, _ button: ghostty_input_mouse_button_e
    ) -> Bool {
        guard let surface else { return false }
        // A click can arrive without a preceding move, e.g. after a tab switch.
        mouseMoved(with: event)
        return ghostty_surface_mouse_button(surface, state, button, event.modifierFlags.ghosttyMods)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        button(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_LEFT)
    }

    override func mouseUp(with event: NSEvent) { button(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_LEFT) }

    override func rightMouseDown(with event: NSEvent) {
        if !button(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_RIGHT) { super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if !button(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_RIGHT) { super.rightMouseUp(with: event) }
    }

    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { button(event, GHOSTTY_MOUSE_PRESS, GHOSTTY_MOUSE_MIDDLE) }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { button(event, GHOSTTY_MOUSE_RELEASE, GHOSTTY_MOUSE_MIDDLE) }
    }

    override func mouseMoved(with event: NSEvent) {
        guard let surface else { return }
        let point = convert(event.locationInWindow, from: nil)
        ghostty_surface_mouse_pos(surface, point.x, bounds.height - point.y, event.modifierFlags.ghosttyMods)
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func rightMouseDragged(with event: NSEvent) { mouseMoved(with: event) }
    override func otherMouseDragged(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseExited(with event: NSEvent) {
        // A drag keeps reporting its position; otherwise mark it as outside.
        guard let surface, NSEvent.pressedMouseButtons == 0 else { return }
        ghostty_surface_mouse_pos(surface, -1, -1, event.modifierFlags.ghosttyMods)
    }

    override func scrollWheel(with event: NSEvent) {
        guard let surface else { return }
        let precise = event.hasPreciseScrollingDeltas
        let factor: CGFloat = precise ? 2 : 1
        let momentum: ghostty_input_mouse_momentum_e = switch event.momentumPhase {
        case .began: GHOSTTY_MOUSE_MOMENTUM_BEGAN
        case .stationary: GHOSTTY_MOUSE_MOMENTUM_STATIONARY
        case .changed: GHOSTTY_MOUSE_MOMENTUM_CHANGED
        case .ended: GHOSTTY_MOUSE_MOMENTUM_ENDED
        case .cancelled: GHOSTTY_MOUSE_MOMENTUM_CANCELLED
        case .mayBegin: GHOSTTY_MOUSE_MOMENTUM_MAY_BEGIN
        default: GHOSTTY_MOUSE_MOMENTUM_NONE
        }
        // Packed: bit 0 is precision, bits 1-3 are momentum.
        let mods = (precise ? 1 : 0) | Int32(momentum.rawValue) << 1
        ghostty_surface_mouse_scroll(surface, event.scrollingDeltaX * factor, event.scrollingDeltaY * factor, mods)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Paste", action: #selector(paste(_:)), keyEquivalent: "")
        return menu
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        guard let surface else { return }
        if exited {
            // Return or keypad Enter.
            if event.keyCode == 36 || event.keyCode == 76 { onReconnect?() }
            return
        }

        // Settings such as macos-option-as-alt change how keys translate.
        let translated = ghostty_surface_key_translation_mods(surface, event.modifierFlags.ghosttyMods)
        var translationMods = event.modifierFlags
        for (flag, bit) in [(NSEvent.ModifierFlags.shift, GHOSTTY_MODS_SHIFT), (.control, GHOSTTY_MODS_CTRL),
                            (.option, GHOSTTY_MODS_ALT), (.command, GHOSTTY_MODS_SUPER)] {
            if translated.rawValue & bit.rawValue != 0 { translationMods.insert(flag) } else { translationMods.remove(flag) }
        }
        // Reuse the original event when nothing changed: Korean input relies on it.
        let translationEvent = translationMods == event.modifierFlags ? event : NSEvent.keyEvent(
            with: event.type, location: event.locationInWindow, modifierFlags: translationMods,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: event.characters(byApplyingModifiers: translationMods) ?? "",
            charactersIgnoringModifiers: event.charactersIgnoringModifiers ?? "",
            isARepeat: event.isARepeat, keyCode: event.keyCode) ?? event

        let action = event.isARepeat ? GHOSTTY_ACTION_REPEAT : GHOSTTY_ACTION_PRESS
        keyTextAccumulator = []
        defer { keyTextAccumulator = nil }
        let wasComposing = markedText.length > 0
        let layoutBefore = wasComposing ? nil : Self.keyboardLayout
        lastPerformKeyEvent = nil

        interpretKeyEvents([translationEvent])

        // The key switched the input source; it isn't meant for the terminal.
        if !wasComposing && layoutBefore != Self.keyboardLayout { return }

        syncPreedit(clearIfNeeded: wasComposing)
        let composing = markedText.length > 0 || wasComposing
        // Control characters during composition belong to the input method.
        func isSuppressed(_ text: String?) -> Bool {
            guard composing, let text, text.unicodeScalars.count == 1 else { return false }
            return text.unicodeScalars.first!.value < 0x20
        }

        let committed = keyTextAccumulator ?? []
        if wasComposing && !committed.isEmpty {
            for text in committed where !isSuppressed(text) { sendText(text, action) }
            // Arrows that ended the composition still need to move the cursor.
            // Plain left doesn't: AppKit already leaves the caret in place.
            let modified = !event.modifierFlags.isDisjoint(with: [.shift, .control, .option, .command])
            if [124, 125, 126].contains(event.keyCode) || (event.keyCode == 123 && modified) {
                sendKey(action, event, translationMods: translationMods)
            }
        } else if !committed.isEmpty {
            for text in committed where !isSuppressed(text) {
                sendKey(action, event, translationMods: translationMods, text: text)
            }
        } else if !isSuppressed(event.characters) {
            sendKey(action, event, translationMods: translationMods,
                    text: translationEvent.ghosttyCharacters, composing: composing)
        }
    }

    override func keyUp(with event: NSEvent) {
        if !exited { sendKey(GHOSTTY_ACTION_RELEASE, event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, focused, let surface, !exited else { return false }

        // Nacre's own shortcuts win over Ghostty's (tabs, search, copy).
        if event.modifierFlags.contains(.command), NSApp.mainMenu?.performKeyEquivalent(with: event) == true {
            return true
        }

        var key = event.ghosttyKey(GHOSTTY_ACTION_PRESS)
        let isBinding = (event.characters ?? "").withCString { text in
            key.text = text
            return ghostty_surface_key_is_binding(surface, key, nil)
        }
        if isBinding {
            keyDown(with: event)
            return true
        }

        let equivalent: String
        switch event.charactersIgnoringModifiers {
        case "\r" where event.modifierFlags.contains(.control):
            equivalent = "\r"
        case "/" where event.modifierFlags.contains(.control)
            && event.modifierFlags.isDisjoint(with: [.shift, .command, .option]):
            // macOS beeps on C-/, which terminals treat as C-_ anyway.
            equivalent = "_"
        case "\r", "/":
            return false
        default:
            // AppKit synthesises some events with a zero timestamp.
            guard event.timestamp != 0 else { return false }
            guard !event.modifierFlags.isDisjoint(with: [.command, .control]) else {
                lastPerformKeyEvent = nil
                return false
            }
            guard lastPerformKeyEvent == event.timestamp else {
                lastPerformKeyEvent = event.timestamp
                return false
            }
            lastPerformKeyEvent = nil
            equivalent = event.characters ?? ""
        }

        guard let final = NSEvent.keyEvent(
            with: .keyDown, location: event.locationInWindow, modifierFlags: event.modifierFlags,
            timestamp: event.timestamp, windowNumber: event.windowNumber, context: nil,
            characters: equivalent, charactersIgnoringModifiers: equivalent,
            isARepeat: event.isARepeat, keyCode: event.keyCode) else { return false }
        keyDown(with: final)
        return true
    }

    override func flagsChanged(with event: NSEvent) {
        guard !exited, !hasMarkedText() else { return }
        let bit: ghostty_input_mods_e, rightMask: Int32?
        switch event.keyCode {
        case 0x39: (bit, rightMask) = (GHOSTTY_MODS_CAPS, nil)
        case 0x38: (bit, rightMask) = (GHOSTTY_MODS_SHIFT, nil)
        case 0x3C: (bit, rightMask) = (GHOSTTY_MODS_SHIFT, NX_DEVICERSHIFTKEYMASK)
        case 0x3B: (bit, rightMask) = (GHOSTTY_MODS_CTRL, nil)
        case 0x3E: (bit, rightMask) = (GHOSTTY_MODS_CTRL, NX_DEVICERCTLKEYMASK)
        case 0x3A: (bit, rightMask) = (GHOSTTY_MODS_ALT, nil)
        case 0x3D: (bit, rightMask) = (GHOSTTY_MODS_ALT, NX_DEVICERALTKEYMASK)
        case 0x37: (bit, rightMask) = (GHOSTTY_MODS_SUPER, nil)
        case 0x36: (bit, rightMask) = (GHOSTTY_MODS_SUPER, NX_DEVICERCMDKEYMASK)
        default: return
        }
        // Releasing the right key while the left is held is still a release.
        let held = event.modifierFlags.ghosttyMods.rawValue & bit.rawValue != 0
        let side = rightMask.map { event.modifierFlags.rawValue & UInt($0) != 0 } ?? true
        sendKey(held && side ? GHOSTTY_ACTION_PRESS : GHOSTTY_ACTION_RELEASE, event)
    }

    private func sendKey(
        _ action: ghostty_input_action_e, _ event: NSEvent,
        translationMods: NSEvent.ModifierFlags? = nil, text: String? = nil, composing: Bool = false
    ) {
        guard let surface else { return }
        var key = event.ghosttyKey(action, translationMods: translationMods)
        key.composing = composing
        // libghostty encodes control characters itself.
        if let text, let first = text.utf8.first, first >= 0x20 {
            text.withCString { pointer in
                key.text = pointer
                _ = ghostty_surface_key(surface, key)
            }
        } else {
            _ = ghostty_surface_key(surface, key)
        }
    }

    /// Committed text goes in as typed keys, so programs don't see a paste.
    private func sendText(_ text: String, _ action: ghostty_input_action_e) {
        guard let surface, !text.isEmpty else { return }
        var key = ghostty_input_key_s()
        key.action = action
        text.withCString { pointer in
            key.text = pointer
            _ = ghostty_surface_key(surface, key)
        }
    }

    private static var keyboardLayout: String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    // MARK: Clipboard

    @objc func copy(_ sender: Any?) { perform("copy_to_clipboard") }
    @objc func paste(_ sender: Any?) { perform("paste_from_clipboard") }
    override func selectAll(_ sender: Any?) { perform("select_all") }

    private func perform(_ action: String) {
        guard let surface else { return }
        _ = ghostty_surface_binding_action(surface, action, UInt(action.utf8.count))
    }

    func readClipboard(
        _ state: UnsafeMutableRawPointer?, mimes: UnsafePointer<UnsafePointer<CChar>?>?, count: Int, list: Bool
    ) -> ghostty_clipboard_read_result_e {
        guard surface != nil else { return GHOSTTY_CLIPBOARD_READ_UNSUPPORTED }
        // Nacre only shares text with the terminal.
        let text = NSPasteboard.general.string(forType: .string)
        let requested = (0..<count).compactMap { mimes?[$0].map { String(cString: $0) } }
        let mime = requested.first { $0.hasPrefix("text/plain") }
        if let text, let mime {
            completeClipboard(state, contents: [(mime, Data(text.utf8))], available: list ? ["text/plain"] : [])
        } else if list {
            completeClipboard(state, contents: [], available: text == nil ? [] : ["text/plain"])
        } else {
            return GHOSTTY_CLIPBOARD_READ_UNAVAILABLE
        }
        return GHOSTTY_CLIPBOARD_READ_STARTED
    }

    private func completeClipboard(
        _ state: UnsafeMutableRawPointer?, contents: [(mime: String, data: Data)],
        available: [String], confirmed: Bool = false
    ) {
        guard let surface else { return }
        var allocations: [UnsafeMutableRawPointer] = []
        defer { allocations.forEach { free($0) } }
        func cString(_ s: String) -> UnsafePointer<CChar> {
            let copy = strdup(s)!
            allocations.append(copy)
            return UnsafePointer(copy)
        }
        let cContents = contents.map { item in
            let buffer = malloc(max(item.data.count, 1))!
            allocations.append(buffer)
            item.data.withUnsafeBytes { if let base = $0.baseAddress { buffer.copyMemory(from: base, byteCount: $0.count) } }
            return ghostty_clipboard_content_s(
                mime: cString(item.mime), data: buffer.assumingMemoryBound(to: CChar.self), len: item.data.count)
        }
        let cAvailable = available.map { Optional(cString($0)) }
        cContents.withUnsafeBufferPointer { c in
            cAvailable.withUnsafeBufferPointer { a in
                var complete = ghostty_clipboard_complete_s(
                    contents: c.baseAddress, contents_len: c.count,
                    available: a.baseAddress, available_len: a.count,
                    confirmed: confirmed, remember: false)
                ghostty_surface_complete_clipboard_request(surface, &complete, state)
            }
        }
    }

    /// A risky paste, or the remote host asking to read the clipboard.
    func confirmClipboard(
        _ confirm: UnsafePointer<ghostty_clipboard_confirm_s>?, state: UnsafeMutableRawPointer?,
        request: ghostty_clipboard_request_e
    ) {
        // Borrowed memory: copy it before the dialog.
        let c = confirm?.pointee
        let contents = (0..<(c?.contents_len ?? 0)).map { index -> (mime: String, data: Data) in
            let item = c!.contents[index]
            return (String(cString: item.mime), item.len > 0 ? Data(bytes: item.data, count: item.len) : Data())
        }
        let available = (0..<(c?.available_len ?? 0)).compactMap { c!.available[$0].map { String(cString: $0) } }
        let preview = contents.first.map { String(decoding: $0.data, as: UTF8.self) } ?? ""
        let isPaste = request == GHOSTTY_CLIPBOARD_REQUEST_PASTE

        ask(title: isPaste ? "Paste this text?" : "Let the server read your clipboard?",
            message: (isPaste ? "It may run commands as soon as it's pasted.\n\n" : "") + Self.shortened(preview),
            button: isPaste ? "Paste" : "Allow") { [weak self] allowed in
            guard let self, let surface else { return }
            if allowed {
                completeClipboard(state, contents: contents, available: available, confirmed: true)
            } else {
                ghostty_surface_deny_clipboard_request(surface, state)
            }
        }
    }

    func writeClipboard(_ content: UnsafePointer<ghostty_clipboard_content_s>?, count: Int, confirm: Bool) {
        guard let content else { return }
        let items = (0..<count).map { content[$0] }
        guard let item = items.first(where: { String(cString: $0.mime).hasPrefix("text/plain") }),
              item.len > 0 else { return }
        let text = String(decoding: Data(bytes: item.data, count: item.len), as: UTF8.self)
        let write = {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        guard confirm else { return _ = write() }
        ask(title: "Let the server change your clipboard?", message: Self.shortened(text), button: "Allow") { if $0 { _ = write() } }
    }

    /// Keeps the start and the end, and says how much is left out, so nothing
    /// can hide after a long harmless part. Few enough lines to fit on screen.
    private static func shortened(_ text: String) -> String {
        let maxLength = 300, maxLines = 8
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard text.count > 2 * maxLength || lines.count > 2 * maxLines else { return text }
        let start = lines.prefix(maxLines).joined(separator: "\n").prefix(maxLength)
        let end = lines.suffix(maxLines).joined(separator: "\n").suffix(maxLength)
        let hidden = max(text.count - start.count - end.count, 0)
        return "\(start)\n\n[ \(hidden.formatted()) more characters not shown here ]\n\n\(end)"
    }

    private func ask(title: String, message: String, button: String, then: @escaping (Bool) -> Void) {
        // Outside the callback: libghostty may hold locks during it.
        DispatchQueue.main.async { [weak self] in
            let alert = NSAlert()
            alert.messageText = title
            alert.informativeText = message
            alert.addButton(withTitle: button)
            alert.addButton(withTitle: "Cancel")
            if let window = self?.window {
                alert.beginSheetModal(for: window) { then($0 == .alertFirstButtonReturn) }
            } else {
                then(alert.runModal() == .alertFirstButtonReturn)
            }
        }
    }

    private func syncPreedit(clearIfNeeded: Bool = true) {
        guard let surface else { return }
        if markedText.length > 0 {
            let text = markedText.string
            text.withCString { ghostty_surface_preedit(surface, $0, UInt(text.utf8.count)) }
        } else if clearIfNeeded {
            ghostty_surface_preedit(surface, nil, 0)
        }
    }
}

extension TerminalView: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let surface else { return false }
        switch item.action {
        case #selector(copy(_:)): return ghostty_surface_has_selection(surface)
        case #selector(paste(_:)): return !exited && NSPasteboard.general.string(forType: .string) != nil
        default: return true
        }
    }
}

// MARK: - Input methods

extension TerminalView: NSTextInputClient {
    func hasMarkedText() -> Bool { markedText.length > 0 }

    func markedRange() -> NSRange {
        hasMarkedText() ? NSRange(location: 0, length: markedText.length) : NSRange(location: NSNotFound, length: 0)
    }

    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        switch string {
        case let text as NSAttributedString: markedText = NSMutableAttributedString(attributedString: text)
        case let text as String: markedText = NSMutableAttributedString(string: text)
        default: return
        }
        // Outside keyDown (e.g. a layout change mid-composition) nobody else syncs.
        if keyTextAccumulator == nil { syncPreedit() }
    }

    func unmarkText() {
        guard hasMarkedText() else { return }
        markedText = NSMutableAttributedString()
        syncPreedit()
    }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }
    func characterIndex(for point: NSPoint) -> Int { 0 }

    /// Where the input method should show its candidate window.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let surface, let window else { return .zero }
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let rect = NSRect(x: x, y: bounds.height - y, width: range.length == 0 ? 0 : width,
                          height: max(height, cellSize.height))
        return window.convertToScreen(convert(rect, to: nil))
    }

    func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        unmarkText()
        if keyTextAccumulator != nil {
            keyTextAccumulator?.append(text)
        } else if !exited {
            sendText(text, GHOSTTY_ACTION_PRESS)
        }
    }

    override func doCommand(by selector: Selector) {
        // Not calling super avoids the beep. Command keys that AppKit turned
        // into a selector go back through so the terminal can encode them.
        if let lastPerformKeyEvent, let event = NSApp.currentEvent, lastPerformKeyEvent == event.timestamp {
            NSApp.sendEvent(event)
        }
    }
}

// MARK: - Event translation

extension NSEvent.ModifierFlags {
    var ghosttyMods: ghostty_input_mods_e {
        var mods: UInt32 = 0
        if contains(.shift) { mods |= GHOSTTY_MODS_SHIFT.rawValue }
        if contains(.control) { mods |= GHOSTTY_MODS_CTRL.rawValue }
        if contains(.option) { mods |= GHOSTTY_MODS_ALT.rawValue }
        if contains(.command) { mods |= GHOSTTY_MODS_SUPER.rawValue }
        if contains(.capsLock) { mods |= GHOSTTY_MODS_CAPS.rawValue }
        if rawValue & UInt(NX_DEVICERSHIFTKEYMASK) != 0 { mods |= GHOSTTY_MODS_SHIFT_RIGHT.rawValue }
        if rawValue & UInt(NX_DEVICERCTLKEYMASK) != 0 { mods |= GHOSTTY_MODS_CTRL_RIGHT.rawValue }
        if rawValue & UInt(NX_DEVICERALTKEYMASK) != 0 { mods |= GHOSTTY_MODS_ALT_RIGHT.rawValue }
        if rawValue & UInt(NX_DEVICERCMDKEYMASK) != 0 { mods |= GHOSTTY_MODS_SUPER_RIGHT.rawValue }
        return ghostty_input_mods_e(mods)
    }
}

extension NSEvent {
    /// Text and composing are left for the caller, who owns the string's lifetime.
    func ghosttyKey(
        _ action: ghostty_input_action_e, translationMods: NSEvent.ModifierFlags? = nil
    ) -> ghostty_input_key_s {
        var key = ghostty_input_key_s()
        key.action = action
        key.keycode = UInt32(keyCode)
        key.mods = modifierFlags.ghosttyMods
        // Control and command never contribute to the produced text.
        key.consumed_mods = (translationMods ?? modifierFlags).subtracting([.control, .command]).ghosttyMods
        if type == .keyDown || type == .keyUp {
            key.unshifted_codepoint = characters(byApplyingModifiers: [])?.unicodeScalars.first?.value ?? 0
        }
        return key
    }

    var ghosttyCharacters: String? {
        guard let characters else { return nil }
        if characters.count == 1, let scalar = characters.unicodeScalars.first {
            if scalar.value < 0x20 {
                return self.characters(byApplyingModifiers: modifierFlags.subtracting(.control))
            }
            // Function keys live in a private-use range.
            if (0xF700...0xF8FF).contains(scalar.value) { return nil }
        }
        return characters
    }
}
