import AppKit
import GizletCore
import SwiftUI

/// Reads the keyboard and controllers while the controller settings are open,
/// and turns the next key or button pressed into a binding when asked. Keys
/// still move around the sheet unless a binding is being captured or the
/// keyboard is being tested.
@MainActor @Observable
final class ControllerTester {
    enum Capture: Equatable {
        case key(Int)
        case position(Int)
    }

    var capture: Capture? {
        didSet { positionsAtCapture = positionsHeld }
    }
    /// Whether the keys the mapping covers act only as Gizlet controls, so
    /// Tab, the arrows, Space, Return and Escape can be tested too. Releasing
    /// Escape ends it.
    var testingKeys = false
    private(set) var keysHeld: Set<String> = []
    private(set) var pads: [Gamepads.Connected] = []
    @ObservationIgnored private let gamepads = Gamepads()
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var resign: NSObjectProtocol?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var positionsAtCapture: Set<String> = []
    @ObservationIgnored private var escapeEndsTest = false
    @ObservationIgnored private var bind: (Capture, String) -> Void = { _, _ in }

    var controllersAvailable: Bool { gamepads.available }

    /// The positions held on any controller, the triggers past half-way among them.
    var positionsHeld: Set<String> {
        var held = Set<String>()
        for connected in pads {
            held.formUnion(connected.pad.buttons)
            if connected.pad.axes[4] >= 0.5 { held.insert("left_trigger") }
            if connected.pad.axes[5] >= 0.5 { held.insert("right_trigger") }
        }
        return held
    }

    func start(bind: @escaping (Capture, String) -> Void) {
        self.bind = bind
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            let key = KeyEvent(event)
            let consumed = MainActor.assumeIsolated { self?.handle(key) ?? false }
            return consumed ? nil : event
        }
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keysHeld = [] }
        }
        gamepads.start()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resign { NotificationCenter.default.removeObserver(resign) }
        monitor = nil
        resign = nil
        timer?.invalidate()
        timer = nil
        gamepads.stop()
        pads = []
        keysHeld = []
        capture = nil
        testingKeys = false
        escapeEndsTest = false
    }

    private struct KeyEvent: Sendable {
        let type: NSEvent.EventType
        let code: UInt16
        let flags: NSEvent.ModifierFlags
        let isRepeat: Bool

        init(_ event: NSEvent) {
            type = event.type
            code = event.keyCode
            flags = event.modifierFlags
            isRepeat = event.type == .keyDown && event.isARepeat
        }
    }

    /// Shows the keys the mapping covers as held, and says whether it consumed
    /// the event: only while capturing a key or testing the keyboard, so they
    /// do not also reach the sheet's controls. ⌘ shortcuts always go on.
    private func handle(_ event: KeyEvent) -> Bool {
        guard let key = InputMapping.key(forMacKeyCode: event.code) else { return false }
        let consume: Bool
        if case .key = capture { consume = true } else { consume = testingKeys }
        switch event.type {
        case .flagsChanged:
            guard let mask = InputMapping.macModifierMask(forKeyCode: event.code) else { return false }
            if event.flags.rawValue & mask != 0 { press(key) } else { keysHeld.remove(key) }
            return false
        case .keyDown:
            if event.flags.contains(.command) { return false }
            if !event.isRepeat {
                if key == "Escape", testingKeys, capture == nil { escapeEndsTest = true }
                press(key)
            }
            return consume
        case .keyUp:
            keysHeld.remove(key)
            if key == "Escape", escapeEndsTest {
                escapeEndsTest = false
                testingKeys = false
                return true
            }
            return consume && !event.flags.contains(.command)
        default:
            return false
        }
    }

    private func press(_ key: String) {
        keysHeld.insert(key)
        if case .key = capture, let capture {
            self.capture = nil
            bind(capture, key)
        }
    }

    private func poll() {
        let next = gamepads.poll()
        if next != pads { pads = next }
        guard case .position = capture, let capture else { return }
        let held = positionsHeld
        if let position = InputMapping.positions.first(where: { held.contains($0) && !positionsAtCapture.contains($0) }) {
            self.capture = nil
            bind(capture, position)
        } else {
            positionsAtCapture.formIntersection(held)
        }
    }
}

/// Settings → Controllers: which keys and controller buttons act as each
/// Gizlet control in the apps this profile opens, with a live test.
struct ControllersSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.l) private var l
    @Environment(\.dismiss) private var dismiss
    @State private var tester = ControllerTester()

    var body: some View {
        let mapping = model.input
        let state = mapping.resolve(keys: tester.keysHeld, pads: tester.pads.map(\.pad))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(l("Controllers", "控制器", "コントローラー", "控制器")).font(.title2.bold())
                Spacer()
                Button(l("Restore Defaults", "恢复默认", "デフォルトに戻す", "恢復預設")) { model.updateInput { $0 = .defaults } }
                    .disabled(mapping == .defaults)
                Button(l("Done", "完成", "完了", "完成")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            Text(ControllersSheet.note(l)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            devices
            HStack(alignment: .top, spacing: 18) {
                bindings(mapping, state)
                VStack(alignment: .leading, spacing: 16) {
                    keyboardTest
                    StickTest(title: l("Left stick", "左摇杆", "左スティック", "左搖桿"), raw: state.raw[0], after: state.sticks[0],
                              deadzone: deadzone(0, mapping))
                    StickTest(title: l("Right stick", "右摇杆", "右スティック", "右搖桿"), raw: state.raw[1], after: state.sticks[1],
                              deadzone: deadzone(1, mapping))
                    TriggerTest(name: "L2", value: state.triggers[0])
                    TriggerTest(name: "R2", value: state.triggers[1])
                }
                .frame(width: 230)
            }
        }
        .padding(20)
        .frame(width: 820, height: 660)
        .onAppear {
            tester.start { [model] capture, name in
                model.updateInput { mapping in
                    switch capture {
                    case .key(let target): mapping.bind(key: name, to: target)
                    case .position(let target): mapping.bind(position: name, to: target)
                    }
                }
            }
        }
        .onDisappear { tester.stop() }
    }

    private var keyboardTest: some View {
        @Bindable var tester = tester
        return VStack(alignment: .leading, spacing: 6) {
            Toggle(l("Test Keyboard", "测试键盘", "キーボードをテスト", "測試鍵盤"), isOn: $tester.testingKeys)
                .toggleStyle(.button)
            Text(tester.testingKeys
                 ? l("Keys act only as Gizlet controls here. Press Esc to stop.",
                     "这里的按键只作为 Gizlet 按键。按 Esc 停止。",
                     "ここではキーはGizletの操作としてのみ働きます。Escで終了します。",
                     "這裡的按鍵只作為 Gizlet 按鍵。按 Esc 停止。")
                 : l("Tests Tab, the arrows, Space, Return and Esc as well, instead of moving around this sheet.",
                     "同时测试 Tab、方向键、空格、Return 和 Esc，而不是在此页面中移动。",
                     "Tab、矢印、スペース、Return、Escも、このシートを移動せずにテストします。",
                     "同時測試 Tab、方向鍵、空白鍵、Return 和 Esc，而不是在此頁面中移動。"))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    static func note(_ l: Localizer) -> String {
        l("Apps that support Gizlet's controller settings, such as Models Viewer, use these keys and buttons from the next time they open. Other apps keep their own keys. Escape, Tab, the function keys and the modifier keys belong to the system and cannot be bound.",
          "支持 Gizlet 控制器设置的应用（例如 Models Viewer）下次打开时会使用这些按键。其他应用仍使用各自的按键。Esc、Tab、功能键和修饰键属于系统，不能绑定。",
          "Gizletのコントローラー設定に対応したアプリ（Models Viewerなど）は、次に開いたときからこのキーとボタンを使います。ほかのアプリはそれぞれのキーのままです。Esc、Tab、ファンクションキー、修飾キーはシステムが使うため割り当てられません。",
          "支援 Gizlet 控制器設定的應用（例如 Models Viewer）下次開啟時會使用這些按鍵。其他應用仍使用各自的按鍵。Esc、Tab、功能鍵和修飾鍵屬於系統，不能綁定。")
    }

    private var devices: some View {
        let text: String
        if !tester.controllersAvailable {
            text = l("Controllers cannot be read in this build of Gizlet; the keyboard can still be set up and tested.",
                     "这个 Gizlet 版本无法读取手柄，键盘仍可设置和测试。",
                     "このGizletではコントローラーを読み取れません。キーボードは設定とテストができます。",
                     "這個 Gizlet 版本無法讀取手把，鍵盤仍可設定和測試。")
        } else if tester.pads.isEmpty {
            text = l("No controller connected. Connect one by USB or Bluetooth to test it; press keys to test the keyboard.",
                     "没有连接手柄。用 USB 或蓝牙连接后即可测试；按键盘上的键可以测试键盘。",
                     "コントローラーが接続されていません。USBかBluetoothで接続するとテストできます。キーを押すとキーボードをテストできます。",
                     "沒有連接手把。用 USB 或藍牙連接後即可測試；按鍵盤上的鍵可以測試鍵盤。")
        } else {
            text = l("Connected: ", "已连接：", "接続中：", "已連接：") + tester.pads.map(\.name).joined(separator: ", ")
        }
        return Label(text, systemImage: tester.pads.isEmpty ? "keyboard" : "gamecontroller")
            .font(.callout)
    }

    private func deadzone(_ side: Int, _ mapping: InputMapping) -> Binding<Double> {
        Binding(get: { mapping.deadzones[side] }, set: { value in
            model.updateInput { $0.deadzones[side] = InputMapping.clampDeadzone((value * 100).rounded() / 100) }
        })
    }

    private func bindings(_ mapping: InputMapping, _ state: InputMapping.State) -> some View {
        let positionsHeld = tester.positionsHeld
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(l("Control", "控制", "操作", "控制")).frame(width: 104, alignment: .leading)
                Text(l("Keyboard", "键盘", "キーボード", "鍵盤")).frame(width: 236, alignment: .leading)
                Text(l("Controller", "手柄", "コントローラー", "手把"))
            }
            .font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 6)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(InputMapping.targets.indices, id: \.self) { target in
                        BindingRow(target: target, label: targetName(target),
                                   pressed: target < InputMapping.buttonCount ? state.buttons[target] : stickKeyHeld(target, mapping),
                                   keys: mapping.keyboard[target],
                                   positions: target < InputMapping.buttonCount ? mapping.gamepad[target] : nil,
                                   keysHeld: tester.keysHeld, positionsHeld: positionsHeld, tester: tester,
                                   unbindKey: { key in model.updateInput { $0.unbind(key: key, from: target) } },
                                   unbindPosition: { position in model.updateInput { $0.unbind(position: position, from: target) } })
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func stickKeyHeld(_ target: Int, _ mapping: InputMapping) -> Bool {
        mapping.keyboard[target].contains { tester.keysHeld.contains($0) }
    }

    private func targetName(_ target: Int) -> String {
        let left = l("Left stick", "左摇杆", "左スティック", "左搖桿")
        let right = l("Right stick", "右摇杆", "右スティック", "右搖桿")
        let dpad = l("D-pad", "十字键", "十字キー", "十字鍵")
        return switch InputMapping.targets[target] {
        case "up": "\(dpad) ↑"
        case "down": "\(dpad) ↓"
        case "left": "\(dpad) ←"
        case "right": "\(dpad) →"
        case "select": "Select"
        case "start": "Start"
        case "left_stick_up": "\(left) ↑"
        case "left_stick_down": "\(left) ↓"
        case "left_stick_left": "\(left) ←"
        case "left_stick_right": "\(left) →"
        case "right_stick_up": "\(right) ↑"
        case "right_stick_down": "\(right) ↓"
        case "right_stick_left": "\(right) ←"
        case "right_stick_right": "\(right) →"
        case let name: name.uppercased()
        }
    }
}

private struct BindingRow: View {
    @Environment(\.l) private var l
    let target: Int
    let label: String
    let pressed: Bool
    let keys: [String]
    let positions: [String]?
    let keysHeld: Set<String>
    let positionsHeld: Set<String>
    let tester: ControllerTester
    let unbindKey: (String) -> Void
    let unbindPosition: (String) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(pressed ? Color.accentColor : Color.secondary.opacity(0.25)).frame(width: 8, height: 8)
                Text(label).fontWeight(pressed ? .semibold : .regular).lineLimit(1)
            }
            .frame(width: 104, alignment: .leading)
            chips(keys, held: keysHeld, name: keyName, remove: unbindKey, capture: .key(target),
                  prompt: l("Press a key", "按下一个键", "キーを押す", "按下一個鍵"))
                .frame(width: 236, alignment: .leading)
            if let positions {
                chips(positions, held: positionsHeld, name: positionName, remove: unbindPosition, capture: .position(target),
                      prompt: l("Press a button", "按下一个按钮", "ボタンを押す", "按下一個按鈕"))
            } else {
                Text(l("Stick", "摇杆", "スティック", "搖桿")).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6).fill(pressed ? Color.accentColor.opacity(0.12) : .clear))
    }

    private func chips(_ names: [String], held: Set<String>, name: @escaping (String) -> String, remove: @escaping (String) -> Void,
                       capture: ControllerTester.Capture, prompt: String) -> some View {
        HStack(spacing: 4) {
            ForEach(names, id: \.self) { item in
                Button { remove(item) } label: {
                    HStack(spacing: 3) {
                        Text(name(item)).lineLimit(1)
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(held.contains(item) ? Color.accentColor.opacity(0.35) : Color.secondary.opacity(0.15)))
                }
                .buttonStyle(.plain)
                .help(l("Remove", "移除", "削除", "移除"))
            }
            let capturing = tester.capture == capture
            Button { tester.capture = capturing ? nil : capture } label: {
                if capturing { Text(prompt).font(.caption) } else { Image(systemName: "plus") }
            }
            .buttonStyle(.borderless)
            .help(l("Add", "添加", "追加", "新增"))
        }
    }

    private func keyName(_ key: String) -> String {
        if key.hasPrefix("Key") || key.hasPrefix("Digit") { return String(key.last!) }
        return switch key {
        case "ArrowUp": "↑"
        case "ArrowDown": "↓"
        case "ArrowLeft": "←"
        case "ArrowRight": "→"
        case "Enter": "↩"
        case "Space": l("Space", "空格", "スペース", "空白鍵")
        case "Escape": "esc"
        case "Backspace": "⌫"
        case "Tab": "⇥"
        case "Minus": "-"
        case "Equal": "="
        case "BracketLeft": "["
        case "BracketRight": "]"
        case "Backslash": "\\"
        case "Semicolon": ";"
        case "Quote": "'"
        case "Backquote": "`"
        case "Comma": ","
        case "Period": "."
        case "Slash": "/"
        case "ShiftLeft": l("Left ⇧", "左 ⇧", "左 ⇧", "左 ⇧")
        case "ShiftRight": l("Right ⇧", "右 ⇧", "右 ⇧", "右 ⇧")
        case "ControlLeft": l("Left ⌃", "左 ⌃", "左 ⌃", "左 ⌃")
        case "ControlRight": l("Right ⌃", "右 ⌃", "右 ⌃", "右 ⌃")
        case "AltLeft": l("Left ⌥", "左 ⌥", "左 ⌥", "左 ⌥")
        case "AltRight": l("Right ⌥", "右 ⌥", "右 ⌥", "右 ⌥")
        default: key
        }
    }

    private func positionName(_ position: String) -> String {
        switch position {
        case "south": l("Bottom", "下键", "下ボタン", "下鍵")
        case "east": l("Right", "右键", "右ボタン", "右鍵")
        case "west": l("Left", "左键", "左ボタン", "左鍵")
        case "north": l("Top", "上键", "上ボタン", "上鍵")
        case "back": l("Back", "返回键", "バック", "返回鍵")
        case "guide": l("Home", "主页键", "ホーム", "主頁鍵")
        case "start": l("Start", "开始键", "スタート", "開始鍵")
        case "left_stick": l("L stick press", "按下左摇杆", "左スティック押し込み", "按下左搖桿")
        case "right_stick": l("R stick press", "按下右摇杆", "右スティック押し込み", "按下右搖桿")
        case "left_shoulder": "LB"
        case "right_shoulder": "RB"
        case "left_trigger": "LT"
        case "right_trigger": "RT"
        case "dpad_up": "D-pad ↑"
        case "dpad_down": "D-pad ↓"
        case "dpad_left": "D-pad ←"
        case "dpad_right": "D-pad →"
        default: position
        }
    }
}

/// A stick's position as reported and past its dead zone, with the dead zone's setting.
private struct StickTest: View {
    @Environment(\.l) private var l
    let title: String
    let raw: InputMapping.Stick
    let after: InputMapping.Stick
    @Binding var deadzone: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            HStack(alignment: .center, spacing: 12) {
                Canvas { context, size in
                    let radius = min(size.width, size.height) / 2 - 2
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    func circle(_ r: CGFloat, at point: CGPoint = center) -> Path {
                        Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
                    }
                    func point(_ stick: InputMapping.Stick) -> CGPoint {
                        CGPoint(x: center.x + radius * min(max(stick.x, -1), 1), y: center.y + radius * min(max(stick.y, -1), 1))
                    }
                    context.fill(circle(radius), with: .color(.secondary.opacity(0.1)))
                    context.stroke(circle(radius), with: .color(.secondary.opacity(0.5)))
                    context.fill(circle(radius * deadzone), with: .color(.secondary.opacity(0.22)))
                    context.fill(circle(5, at: point(raw)), with: .color(.secondary))
                    context.fill(circle(5, at: point(after)), with: .color(.accentColor))
                }
                .frame(width: 84, height: 84)
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(l("Reported", "原始值", "入力値", "原始值")).font(.caption).foregroundStyle(.secondary)
                    Text(format(raw)).font(.caption.monospacedDigit())
                    Text(l("Past dead zone", "死区后", "デッドゾーン適用後", "死區後")).font(.caption).foregroundStyle(.secondary)
                    Text(format(after)).font(.caption.monospacedDigit()).foregroundStyle(Color.accentColor)
                }
            }
            HStack {
                Text(l("Dead zone", "死区", "デッドゾーン", "死區")).font(.caption)
                Slider(value: $deadzone, in: 0...InputMapping.maximumDeadzone)
                Text(String(format: "%.2f", deadzone)).font(.caption.monospacedDigit()).frame(width: 32, alignment: .trailing)
            }
        }
    }

    private func format(_ stick: InputMapping.Stick) -> String {
        String(format: "x %+.2f   y %+.2f", stick.x, stick.y)
    }
}

private struct TriggerTest: View {
    let name: String
    let value: Double

    var body: some View {
        HStack {
            Text(name).font(.headline).frame(width: 28, alignment: .leading)
            ProgressView(value: min(max(value, 0), 1))
            Text(String(format: "%.2f", value)).font(.caption.monospacedDigit()).frame(width: 32, alignment: .trailing)
        }
    }
}
