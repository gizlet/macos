import Foundation
@testable import GizletCore
import Testing

/// `desktop-input-cases.json` and `desktop-input-default.json` are copies of
/// gizlet/device-input's `spec/cases.json` and `spec/default.json`, which every
/// implementation of the mapping runs.
@Suite struct InputMappingTests {
    private func stick(_ value: Any?) -> InputMapping.Stick {
        let values = (value as? [NSNumber])?.map(\.doubleValue) ?? [0, 0]
        return InputMapping.Stick(x: values[0], y: values[1])
    }

    private func close(_ a: InputMapping.Stick, _ b: InputMapping.Stick) -> Bool {
        abs(a.x - b.x) < 1e-4 && abs(a.y - b.y) < 1e-4
    }

    @Test func followsTheSharedCases() throws {
        let root = try #require(try JSONSerialization.jsonObject(with: fixture("desktop-input-cases.json")) as? [String: Any])
        let cases = try #require(root["cases"] as? [[String: Any]])
        #expect(cases.count > 20)
        let axes = ["left_x", "left_y", "right_x", "right_y", "left_trigger", "right_trigger"]
        // The Launchers pass GIZLET_SWAP_AB=0: they never swap A and B themselves.
        for testCase in cases where testCase["swap_ab"] as? Bool != true {
            let name = testCase["name"] as? String ?? ""
            let mapping: InputMapping
            switch testCase["config"] {
            case let text as String: mapping = InputMapping.parse(Data(text.utf8)) ?? .defaults
            case let object as [String: Any]: mapping = InputMapping.parse(try JSONSerialization.data(withJSONObject: object)) ?? .defaults
            default: mapping = .defaults
            }
            let input = testCase["input"] as? [String: Any] ?? [:]
            let keys = Set(input["keys"] as? [String] ?? [])
            #expect(keys.isSubset(of: InputMapping.keys), "\(name)")
            let pads = (input["pads"] as? [[String: Any]] ?? []).map { pad in
                let values = pad["axes"] as? [String: NSNumber] ?? [:]
                return InputMapping.Pad(buttons: Set(pad["buttons"] as? [String] ?? []), axes: axes.map { values[$0]?.doubleValue ?? 0 })
            }
            let state = mapping.resolve(keys: keys, pads: pads)
            let expect = testCase["expect"] as? [String: Any] ?? [:]
            let pressed = Set(zip(InputMapping.targets, state.buttons).filter(\.1).map(\.0))
            #expect(pressed == Set(expect["buttons"] as? [String] ?? []), "\(name)")
            for (side, label) in ["left", "right"].enumerated() {
                #expect(close(state.sticks[side], stick(expect["\(label)_stick"])), "\(name): \(label) stick \(state.sticks[side])")
                if let raw = expect["\(label)_raw"] {
                    #expect(close(state.raw[side], stick(raw)), "\(name): \(label) raw \(state.raw[side])")
                }
            }
            for (index, trigger) in ["l2", "r2"].enumerated() {
                let want = (expect[trigger] as? NSNumber)?.doubleValue ?? 0
                #expect(abs(state.triggers[index] - want) < 1e-4, "\(name): \(trigger) \(state.triggers[index])")
            }
        }
    }

    @Test func writesTheSharedDefaultFile() throws {
        let shared = try fixture("desktop-input-default.json")
        #expect(InputMapping.parse(shared) == .defaults)
        #expect(InputMapping.parse(InputMapping.defaults.rendered) == .defaults)
        let ours = try JSONSerialization.jsonObject(with: InputMapping.defaults.rendered) as? NSDictionary
        let theirs = try JSONSerialization.jsonObject(with: shared) as? NSDictionary
        #expect(ours == theirs)
    }

    @Test func neverBindsReservedKeys() {
        var mapping = InputMapping.defaults
        for key in ["Escape", "Tab", "F5", "MetaLeft", "ControlLeft"] {
            let bound = mapping.bind(key: key, to: 4)
            #expect(!bound, "\(key)")
        }
        #expect(mapping == .defaults)
        let bound = mapping.bind(key: "KeyL", to: 12)
        #expect(bound)
        #expect(mapping.keyboard[12] == ["KeyO", "KeyL"])
        #expect(InputMapping.defaults.keyboard.joined().allSatisfy { !InputMapping.reserved.contains($0) })
    }

    @Test func rejectsOtherVersions() {
        for text in [#"{"version": 2}"#, #"{"version": 1.5}"#, #"{"version": true}"#, #"{"version": "1"}"#, "[]", "{"] {
            #expect(InputMapping.parse(Data(text.utf8)) == nil, "\(text)")
        }
        #expect(InputMapping.parse(Data(#"{"version": 1}"#.utf8)) == .defaults)
    }

    @Test func movesAKeyToItsNewTarget() throws {
        var mapping = InputMapping.defaults
        let a = try #require(InputMapping.targets.firstIndex(of: "a"))
        let b = try #require(InputMapping.targets.firstIndex(of: "b"))
        mapping.bind(key: "KeyK", to: b)
        #expect(mapping.keyboard[a] == ["Space", "Enter"])
        #expect(mapping.keyboard[b] == ["Backspace", "KeyJ", "KeyK"])
        #expect(mapping.resolve(keys: ["KeyK"], pads: []).buttons[b])
        mapping.bind(position: "south", to: a)
        #expect(mapping.gamepad[b].isEmpty)
        #expect(mapping.gamepad[a] == ["east", "south"])
        mapping.unbind(key: "KeyK", from: b)
        #expect(!mapping.resolve(keys: ["KeyK"], pads: []).buttons.contains(true))
        let reread = try #require(InputMapping.parse(mapping.rendered))
        #expect(reread == mapping)
    }

    @Test func keepsDeadzonesInRange() throws {
        var mapping = InputMapping.defaults
        mapping.deadzones = [InputMapping.clampDeadzone(2), InputMapping.clampDeadzone(0.354)]
        #expect(mapping.deadzones == [0.9, 0.354])
        #expect(try #require(InputMapping.parse(mapping.rendered)).deadzones == [0.9, 0.354])
    }

    @Test func namesMacKeysByPosition() {
        #expect(InputMapping.key(forMacKeyCode: 0x28) == "KeyK")
        #expect(InputMapping.key(forMacKeyCode: 0x7E) == "ArrowUp")
        #expect(InputMapping.key(forMacKeyCode: 0x3C) == "ShiftRight")
        #expect(InputMapping.key(forMacKeyCode: 0x37) == "MetaLeft")
        #expect(InputMapping.key(forMacKeyCode: 0x7A) == "F1")
        #expect(InputMapping.key(forMacKeyCode: 0x72) == nil)
        #expect(Set(InputMapping.macKeyCodes.values) == Set(InputMapping.keys))
        #expect(InputMapping.macKeyCodes.count == InputMapping.keys.count)
    }

    @Test func keepsTheMappingInTheProfileOnlyWhenChanged() throws {
        let store = ProfileStore(directory: try temporaryDirectory())
        #expect(store.loadInput() == .defaults)
        #expect(store.inputConfigPath == nil)
        var mapping = InputMapping.defaults
        mapping.bind(key: "KeyK", to: 5)
        try store.save(mapping)
        #expect(store.inputConfigPath == store.inputFile.path)
        #expect(store.loadInput() == mapping)
        try store.save(InputMapping.defaults)
        #expect(store.inputConfigPath == nil)
        try store.save(InputMapping.defaults)
    }
}
