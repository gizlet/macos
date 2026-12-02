import Darwin
import Foundation
import GizletCore

/// Controllers read through SDL 3 as standard gamepads, the way apps read them
/// through raylib or SDL, so a button has the same position name here as there.
/// SDL is loaded from the app's Frameworks folder when first needed and runs
/// only while the controller settings are open. Without it only the keyboard
/// can be tested.
@MainActor
final class Gamepads {
    struct Connected: Identifiable, Equatable {
        let id: UInt32
        let name: String
        let pad: InputMapping.Pad
    }

    private var opened: [UInt32: OpaquePointer] = [:]
    private var running = false

    var available: Bool { SDL.shared != nil }

    func start() {
        guard !running, let sdl = SDL.shared else { return }
        // Otherwise SDL catches SIGINT and SIGTERM while it runs, and turns them into
        // events nobody reads, so the Launcher would not quit on them.
        _ = sdl.setHint("SDL_NO_SIGNAL_HANDLERS", "1")
        running = sdl.initSubSystem(SDL.initGamepad)
        guard running else { return }
        // State is polled; queued events would only pile up.
        sdl.setGamepadEventsEnabled(false)
        sdl.setJoystickEventsEnabled(false)
    }

    func stop() {
        guard running, let sdl = SDL.shared else { return }
        for pad in opened.values { sdl.closeGamepad(pad) }
        opened = [:]
        sdl.quitSubSystem(SDL.initGamepad)
        running = false
    }

    /// Every connected controller's state now.
    func poll() -> [Connected] {
        guard running, let sdl = SDL.shared else { return [] }
        sdl.updateGamepads()
        var count: Int32 = 0
        var ids: [UInt32] = []
        if let list = sdl.getGamepads(&count) {
            ids = Array(UnsafeBufferPointer(start: list, count: Int(count)))
            sdl.free(list)
        }
        for (id, pad) in opened where !ids.contains(id) {
            sdl.closeGamepad(pad)
            opened[id] = nil
        }
        var connected: [Connected] = []
        for id in ids {
            if opened[id] == nil, let pad = sdl.openGamepad(id) { opened[id] = pad }
            guard let pad = opened[id] else { continue }
            var state = InputMapping.Pad()
            for (index, position) in InputMapping.positions.prefix(SDL.buttonCount).enumerated() where sdl.button(pad, Int32(index)) {
                state.buttons.insert(position)
            }
            for index in 0..<6 {
                let value = Double(sdl.axis(pad, Int32(index))) / 32767
                state.axes[index] = index < 4 ? min(max(value, -1), 1) : min(max(value, 0), 1)
            }
            let name = sdl.name(pad).map { String(cString: $0) } ?? "Controller"
            connected.append(Connected(id: id, name: name, pad: state))
        }
        return connected
    }
}

/// The SDL 3 functions the controller settings use, looked up at run time.
private struct SDL {
    static let initGamepad: UInt32 = 0x0000_2000
    /// `SDL_GAMEPAD_BUTTON_SOUTH` to `SDL_GAMEPAD_BUTTON_DPAD_RIGHT`, the order of `InputMapping.positions`.
    static let buttonCount = 15

    let setHint: @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Bool
    let initSubSystem: @convention(c) (UInt32) -> Bool
    let quitSubSystem: @convention(c) (UInt32) -> Void
    let setGamepadEventsEnabled: @convention(c) (Bool) -> Void
    let setJoystickEventsEnabled: @convention(c) (Bool) -> Void
    let updateGamepads: @convention(c) () -> Void
    let getGamepads: @convention(c) (UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<UInt32>?
    let openGamepad: @convention(c) (UInt32) -> OpaquePointer?
    let closeGamepad: @convention(c) (OpaquePointer) -> Void
    let name: @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
    let button: @convention(c) (OpaquePointer, Int32) -> Bool
    let axis: @convention(c) (OpaquePointer, Int32) -> Int16
    let free: @convention(c) (UnsafeMutableRawPointer?) -> Void

    static let shared: SDL? = load()

    private static func load() -> SDL? {
        guard let library = Bundle.main.privateFrameworksURL?.appendingPathComponent("SDL3.framework/SDL3"),
              let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL)
        else { return nil }
        func find<T>(_ name: String) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
        guard let setHint: @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>) -> Bool = find("SDL_SetHint"),
              let initSubSystem: @convention(c) (UInt32) -> Bool = find("SDL_InitSubSystem"),
              let quitSubSystem: @convention(c) (UInt32) -> Void = find("SDL_QuitSubSystem"),
              let setGamepadEventsEnabled: @convention(c) (Bool) -> Void = find("SDL_SetGamepadEventsEnabled"),
              let setJoystickEventsEnabled: @convention(c) (Bool) -> Void = find("SDL_SetJoystickEventsEnabled"),
              let updateGamepads: @convention(c) () -> Void = find("SDL_UpdateGamepads"),
              let getGamepads: @convention(c) (UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<UInt32>? = find("SDL_GetGamepads"),
              let openGamepad: @convention(c) (UInt32) -> OpaquePointer? = find("SDL_OpenGamepad"),
              let closeGamepad: @convention(c) (OpaquePointer) -> Void = find("SDL_CloseGamepad"),
              let name: @convention(c) (OpaquePointer) -> UnsafePointer<CChar>? = find("SDL_GetGamepadName"),
              let button: @convention(c) (OpaquePointer, Int32) -> Bool = find("SDL_GetGamepadButton"),
              let axis: @convention(c) (OpaquePointer, Int32) -> Int16 = find("SDL_GetGamepadAxis"),
              let free: @convention(c) (UnsafeMutableRawPointer?) -> Void = find("SDL_free")
        else { return nil }
        return SDL(setHint: setHint, initSubSystem: initSubSystem, quitSubSystem: quitSubSystem, setGamepadEventsEnabled: setGamepadEventsEnabled,
                   setJoystickEventsEnabled: setJoystickEventsEnabled, updateGamepads: updateGamepads, getGamepads: getGamepads,
                   openGamepad: openGamepad, closeGamepad: closeGamepad, name: name, button: button, axis: axis, free: free)
    }
}
