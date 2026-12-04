import Foundation

/// A profile's keyboard and controller mapping for the apps it opens, version 1
/// of gizlet/device-input's rules (`spec/` there, whose `cases.json` the tests run).
/// The Launcher saves it as `launcher/input.json` in the profile and passes
/// that path to apps in `GIZLET_INPUT_CONFIG`.
public struct InputMapping: Equatable, Sendable {
    /// What keys can drive: the Gizlet buttons, then the stick directions.
    public static let targets = [
        "up", "down", "left", "right", "a", "b", "x", "y", "l1", "r1", "l2", "r2", "select", "start", "l3", "r3",
        "left_stick_up", "left_stick_down", "left_stick_left", "left_stick_right",
        "right_stick_up", "right_stick_down", "right_stick_left", "right_stick_right",
    ]
    /// The Gizlet buttons are the first targets; controllers map only these.
    public static let buttonCount = 16
    static let l2 = 10

    /// Physical keys by their W3C `KeyboardEvent.code` name.
    public static let keys = [
        "KeyA", "KeyB", "KeyC", "KeyD", "KeyE", "KeyF", "KeyG", "KeyH", "KeyI", "KeyJ", "KeyK", "KeyL", "KeyM",
        "KeyN", "KeyO", "KeyP", "KeyQ", "KeyR", "KeyS", "KeyT", "KeyU", "KeyV", "KeyW", "KeyX", "KeyY", "KeyZ",
        "Digit0", "Digit1", "Digit2", "Digit3", "Digit4", "Digit5", "Digit6", "Digit7", "Digit8", "Digit9",
        "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Enter", "Space", "Escape", "Backspace", "Tab",
        "Minus", "Equal", "BracketLeft", "BracketRight", "Backslash", "Semicolon", "Quote", "Backquote", "Comma", "Period", "Slash",
        "ShiftLeft", "ShiftRight", "ControlLeft", "ControlRight", "AltLeft", "AltRight", "MetaLeft", "MetaRight",
        "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
    ]

    /// Keys no Gizlet button may use: the system's and the browser's own. A file
    /// that lists them has them dropped, and they cannot be bound.
    public static let reserved: Set<String> = [
        "Escape", "Tab", "F1", "F2", "F3", "F4", "F5", "F6", "F7", "F8", "F9", "F10", "F11", "F12",
        "ShiftLeft", "ShiftRight", "ControlLeft", "ControlRight", "AltLeft", "AltRight", "MetaLeft", "MetaRight",
    ]

    /// Controller buttons by position, in SDL 3's `SDL_GamepadButton` order, then the triggers.
    public static let positions = [
        "south", "east", "west", "north", "back", "guide", "start", "left_stick", "right_stick",
        "left_shoulder", "right_shoulder", "dpad_up", "dpad_down", "dpad_left", "dpad_right",
        "left_trigger", "right_trigger",
    ]

    /// Keys for each of `targets`.
    public var keyboard: [[String]]
    /// Controller positions for each Gizlet button.
    public var gamepad: [[String]]
    /// The left and right sticks' dead zones, 0 to 0.9.
    public var deadzones: [Double]

    public static let defaults = InputMapping(
        keyboard: [
            ["ArrowUp", "KeyW"], ["ArrowDown", "KeyS"], ["ArrowLeft", "KeyA"], ["ArrowRight", "KeyD"],
            ["Space", "Enter", "KeyK"], ["Backspace", "KeyJ"], ["KeyI"], ["KeyU"],
            ["KeyQ"], ["KeyE"], ["KeyZ"], ["KeyC"], ["KeyO"], ["KeyP"], [], [],
            [], [], [], [], ["KeyR"], ["KeyF"], [], [],
        ],
        gamepad: [
            ["dpad_up"], ["dpad_down"], ["dpad_left"], ["dpad_right"],
            ["east"], ["south"], ["north"], ["west"],
            ["left_shoulder"], ["right_shoulder"], ["left_trigger"], ["right_trigger"],
            ["back"], ["start"], ["left_stick"], ["right_stick"],
        ],
        deadzones: [0.2, 0.18])

    public static let maximumDeadzone = 0.9

    /// A configuration file's mapping: the defaults with each target it lists
    /// replaced. Reserved keys are dropped; a target whose listed keys were all
    /// reserved keeps its defaults. `nil` when the file is not a version 1 configuration.
    public static func parse(_ data: Data) -> InputMapping? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = number(root["version"]), !CFNumberIsFloatType(version as CFNumber), version.intValue == 1
        else { return nil }
        var mapping = InputMapping.defaults
        if let keyboard = root["keyboard"] as? [String: Any] {
            for (index, target) in targets.enumerated() {
                guard let names = keyboard[target] as? [Any] else { continue }
                let listed = known(names, in: keys)
                let allowed = listed.filter { !reserved.contains($0) }
                if allowed.isEmpty && !listed.isEmpty { continue }
                mapping.keyboard[index] = allowed
            }
        }
        if let gamepad = root["gamepad"] as? [String: Any] {
            for (index, target) in targets.prefix(buttonCount).enumerated() {
                if let names = gamepad[target] as? [Any] { mapping.gamepad[index] = known(names, in: positions) }
            }
        }
        if let sticks = root["sticks"] as? [String: Any] {
            for (index, side) in ["left", "right"].enumerated() {
                if let value = number((sticks[side] as? [String: Any])?["deadzone"]) {
                    mapping.deadzones[index] = clampDeadzone(value.doubleValue)
                }
            }
        }
        return mapping
    }

    /// A JSON number, not a Boolean, which JSONSerialization also returns as NSNumber.
    private static func number(_ value: Any?) -> NSNumber? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number
    }

    private static func known(_ names: [Any], in table: [String]) -> [String] {
        var out: [String] = []
        for case let name as String in names where table.contains(name) && !out.contains(name) { out.append(name) }
        return out
    }

    public static func clampDeadzone(_ value: Double) -> Double {
        min(max(value, 0), maximumDeadzone)
    }

    /// The file the Launcher writes: every target and both dead zones, in a fixed order.
    public var rendered: Data {
        func section(_ lists: [[String]]) -> String {
            zip(Self.targets, lists).map { target, names in
                "    \"\(target)\": [\(names.map { "\"\($0)\"" }.joined(separator: ", "))]"
            }.joined(separator: ",\n")
        }
        func number(_ value: Double) -> String { "\((value * 1000).rounded() / 1000)" }
        let text = """
        {
          "version": 1,
          "keyboard": {
        \(section(keyboard))
          },
          "gamepad": {
        \(section(gamepad))
          },
          "sticks": {
            "left": { "deadzone": \(number(deadzones[0])) },
            "right": { "deadzone": \(number(deadzones[1])) }
          }
        }

        """
        return Data(text.utf8)
    }

    /// Makes `key` act as `target` alone: one key drives one target. False, and
    /// nothing changes, for a reserved key.
    @discardableResult
    public mutating func bind(key: String, to target: Int) -> Bool {
        guard !Self.reserved.contains(key) else { return false }
        for index in keyboard.indices { keyboard[index].removeAll { $0 == key } }
        keyboard[target].append(key)
        return true
    }

    /// Makes the controller button at `position` act as the Gizlet button `target` alone.
    public mutating func bind(position: String, to target: Int) {
        for index in gamepad.indices { gamepad[index].removeAll { $0 == position } }
        gamepad[target].append(position)
    }

    public mutating func unbind(key: String, from target: Int) {
        keyboard[target].removeAll { $0 == key }
    }

    public mutating func unbind(position: String, from target: Int) {
        gamepad[target].removeAll { $0 == position }
    }

    /// One controller's state as a standard gamepad.
    public struct Pad: Equatable, Sendable {
        /// The positions held, the triggers aside.
        public var buttons: Set<String>
        /// Left x and y, right x and y, right and down positive in -1...1; then
        /// the left and right triggers in 0...1.
        public var axes: [Double]

        public init(buttons: Set<String> = [], axes: [Double] = Array(repeating: 0, count: 6)) {
            self.buttons = buttons
            self.axes = axes
        }
    }

    public struct Stick: Equatable, Sendable {
        public var x: Double
        public var y: Double

        public init(x: Double, y: Double) {
            self.x = x
            self.y = y
        }

        public static let zero = Stick(x: 0, y: 0)
    }

    /// What apps read for a frame.
    public struct State: Equatable, Sendable {
        /// Which Gizlet buttons are down, in `targets` order.
        public var buttons = Array(repeating: false, count: InputMapping.buttonCount)
        /// The left and right sticks as reported, or the stick keys held, which replace them.
        public var raw = [Stick.zero, .zero]
        /// The sticks past their dead zones.
        public var sticks = [Stick.zero, .zero]
        /// L2 and R2, 0...1.
        public var triggers = [0.0, 0.0]

        public init() {}
    }

    /// The Gizlet controls for the keys held and the controllers connected.
    public func resolve(keys held: Set<String>, pads: [Pad]) -> State {
        var buttons = Set<String>()
        var axes = Array(repeating: 0.0, count: 6)
        for pad in pads {
            buttons.formUnion(pad.buttons)
            for (index, value) in pad.axes.prefix(6).enumerated() where abs(value) > abs(axes[index]) { axes[index] = value }
        }
        func value(_ position: String) -> Double {
            switch position {
            case "left_trigger": axes[4]
            case "right_trigger": axes[5]
            default: buttons.contains(position) ? 1 : 0
            }
        }
        func keyHeld(_ target: Int) -> Bool { keyboard[target].contains { held.contains($0) } }
        var state = State()
        for button in 0..<Self.buttonCount {
            let pressed = gamepad[button].map(value).reduce(keyHeld(button) ? 1 : 0, max)
            state.buttons[button] = pressed >= 0.5
            if button == Self.l2 || button == Self.l2 + 1 { state.triggers[button - Self.l2] = pressed }
        }
        for side in 0..<2 {
            func direction(_ offset: Int) -> Double { keyHeld(Self.buttonCount + 4 * side + offset) ? 1 : 0 }
            let keys = Stick(x: direction(3) - direction(2), y: direction(1) - direction(0))
            if keys != .zero {
                state.raw[side] = keys
                state.sticks[side] = keys
            } else {
                state.raw[side] = Stick(x: axes[2 * side], y: axes[2 * side + 1])
                state.sticks[side] = Self.applyDeadzone(state.raw[side], deadzones[side])
            }
        }
        return state
    }

    /// A stick past a round dead zone: zero inside it, then rising evenly to 1
    /// at full deflection, in the same direction.
    public static func applyDeadzone(_ stick: Stick, _ deadzone: Double) -> Stick {
        let magnitude = (stick.x * stick.x + stick.y * stick.y).squareRoot()
        guard magnitude > deadzone, magnitude > 0 else { return .zero }
        let scale = min((magnitude - deadzone) / (1 - deadzone), 1) / magnitude
        return Stick(x: stick.x * scale, y: stick.y * scale)
    }

    /// The key a Mac virtual key code (`NSEvent.keyCode`) names, by position.
    public static func key(forMacKeyCode code: UInt16) -> String? {
        macKeyCodes[code]
    }

    static let macKeyCodes: [UInt16: String] = [
        0x00: "KeyA", 0x0B: "KeyB", 0x08: "KeyC", 0x02: "KeyD", 0x0E: "KeyE", 0x03: "KeyF", 0x05: "KeyG",
        0x04: "KeyH", 0x22: "KeyI", 0x26: "KeyJ", 0x28: "KeyK", 0x25: "KeyL", 0x2E: "KeyM", 0x2D: "KeyN",
        0x1F: "KeyO", 0x23: "KeyP", 0x0C: "KeyQ", 0x0F: "KeyR", 0x01: "KeyS", 0x11: "KeyT", 0x20: "KeyU",
        0x09: "KeyV", 0x0D: "KeyW", 0x07: "KeyX", 0x10: "KeyY", 0x06: "KeyZ",
        0x1D: "Digit0", 0x12: "Digit1", 0x13: "Digit2", 0x14: "Digit3", 0x15: "Digit4",
        0x17: "Digit5", 0x16: "Digit6", 0x1A: "Digit7", 0x1C: "Digit8", 0x19: "Digit9",
        0x7E: "ArrowUp", 0x7D: "ArrowDown", 0x7B: "ArrowLeft", 0x7C: "ArrowRight",
        0x24: "Enter", 0x31: "Space", 0x35: "Escape", 0x33: "Backspace", 0x30: "Tab",
        0x1B: "Minus", 0x18: "Equal", 0x21: "BracketLeft", 0x1E: "BracketRight", 0x2A: "Backslash",
        0x29: "Semicolon", 0x27: "Quote", 0x32: "Backquote", 0x2B: "Comma", 0x2F: "Period", 0x2C: "Slash",
        0x38: "ShiftLeft", 0x3C: "ShiftRight", 0x3B: "ControlLeft", 0x3E: "ControlRight", 0x3A: "AltLeft", 0x3D: "AltRight",
        0x37: "MetaLeft", 0x36: "MetaRight",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
    ]

    /// For a modifier key's code, the device-dependent `NSEvent.modifierFlags`
    /// bit that is set while that key, left or right, is held.
    public static func macModifierMask(forKeyCode code: UInt16) -> UInt? {
        [0x38: 0x02, 0x3C: 0x04, 0x3B: 0x01, 0x3E: 0x2000, 0x3A: 0x20, 0x3D: 0x40, 0x37: 0x08, 0x36: 0x10][code]
    }
}
