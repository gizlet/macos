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
        _ = sdl.registerGizletUsbGamepads()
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

    /// Probes connected SDL joysticks for Gizlet composite USB HID gamepads and
    /// returns SDL_GAMECONTROLLERCONFIG mapping lines for apps launched by Gizlet.
    static func gizletControllerMappings() -> [String] {
        guard let sdl = SDL.shared else { return [] }
        _ = sdl.setHint("SDL_NO_SIGNAL_HANDLERS", "1")
        guard sdl.initSubSystem(SDL.initGamepad) else { return [] }
        defer { sdl.quitSubSystem(SDL.initGamepad) }
        sdl.setGamepadEventsEnabled(false)
        sdl.setJoystickEventsEnabled(false)
        sdl.updateGamepads()
        return sdl.registerGizletUsbGamepads()
    }
}

/// 16-byte C struct (`in6_addr`, 16 raw bytes) matching `<SDL3/SDL_guid.h>`'s
/// `struct SDL_GUID { Uint8 data[16]; }` ABI on both arm64 and x86_64 macOS.
private typealias SDLGUID = in6_addr

/// The SDL 3 functions the controller settings use, looked up at run time.
private struct SDL {
    static let initGamepad: UInt32 = 0x0000_2000
    /// `SDL_GAMEPAD_BUTTON_SOUTH` to `SDL_GAMEPAD_BUTTON_DPAD_RIGHT`, the order of `InputMapping.positions`.
    static let buttonCount = 15

    typealias GetJoysticksFn = @convention(c) (UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<UInt32>?
    typealias IsGamepadFn = @convention(c) (UInt32) -> Bool
    typealias JoystickU16Fn = @convention(c) (UInt32) -> UInt16
    typealias JoystickNameFn = @convention(c) (UInt32) -> UnsafePointer<CChar>?
    typealias JoystickGUIDFn = @convention(c) (UInt32) -> SDLGUID
    typealias GUIDToStringFn = @convention(c) (SDLGUID, UnsafeMutablePointer<CChar>, Int32) -> Void
    typealias AddMappingFn = @convention(c) (UnsafePointer<CChar>) -> Int32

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
    let getJoysticks: GetJoysticksFn?
    let isGamepad: IsGamepadFn?
    let joystickVendorForID: JoystickU16Fn?
    let joystickProductForID: JoystickU16Fn?
    let joystickVersionForID: JoystickU16Fn?
    let joystickNameForID: JoystickNameFn?
    let joystickGUIDForID: JoystickGUIDFn?
    let guidToString: GUIDToStringFn?
    let addGamepadMapping: AddMappingFn?

    static let shared: SDL? = load()

    /// Registers SDL gamepad mappings for any connected Gizlet USB HID handheld
    /// not yet known to SDL's built-in database, returning every Gizlet mapping line.
    func registerGizletUsbGamepads() -> [String] {
        guard let getJoysticks,
              let joystickVendorForID,
              let joystickProductForID,
              let joystickVersionForID,
              let joystickNameForID,
              let joystickGUIDForID,
              let guidToString,
              let addGamepadMapping
        else { return [] }
        var count: Int32 = 0
        guard let list = getJoysticks(&count) else { return [] }
        let ids = Array(UnsafeBufferPointer(start: list, count: Int(count)))
        free(list)
        var lines: [String] = []
        var buf = [CChar](repeating: 0, count: 64)
        for id in ids {
            let vendor = joystickVendorForID(id)
            let product = joystickProductForID(id)
            let version = joystickVersionForID(id)
            let rawName = joystickNameForID(id).map { String(cString: $0) } ?? ""
            guard GizletUsbGamepad.isMatch(vendor: vendor, product: product, version: version, name: rawName) else {
                continue
            }
            let guid = joystickGUIDForID(id)
            guidToString(guid, &buf, Int32(buf.count))
            let guidStr = String(cString: buf)
            guard !guidStr.isEmpty else { continue }
            let line = GizletUsbGamepad.sdlMappingLine(guid: guidStr, name: rawName, platform: "Mac OS X")
            if isGamepad?(id) != true {
                _ = line.withCString { addGamepadMapping($0) }
            }
            if !lines.contains(line) {
                lines.append(line)
            }
        }
        return lines
    }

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
        let getJoysticks: GetJoysticksFn? = find("SDL_GetJoysticks")
        let isGamepad: IsGamepadFn? = find("SDL_IsGamepad")
        let joystickVendorForID: JoystickU16Fn? = find("SDL_GetJoystickVendorForID")
        let joystickProductForID: JoystickU16Fn? = find("SDL_GetJoystickProductForID")
        let joystickVersionForID: JoystickU16Fn? = find("SDL_GetJoystickProductVersionForID")
        let joystickNameForID: JoystickNameFn? = find("SDL_GetJoystickNameForID")
        let joystickGUIDForID: JoystickGUIDFn? = find("SDL_GetJoystickGUIDForID")
        let guidToString: GUIDToStringFn? = find("SDL_GUIDToString")
        let addGamepadMapping: AddMappingFn? = find("SDL_AddGamepadMapping")
        return SDL(
            setHint: setHint, initSubSystem: initSubSystem, quitSubSystem: quitSubSystem,
            setGamepadEventsEnabled: setGamepadEventsEnabled, setJoystickEventsEnabled: setJoystickEventsEnabled,
            updateGamepads: updateGamepads, getGamepads: getGamepads, openGamepad: openGamepad,
            closeGamepad: closeGamepad, name: name, button: button, axis: axis, free: free,
            getJoysticks: getJoysticks,
            isGamepad: isGamepad,
            joystickVendorForID: joystickVendorForID,
            joystickProductForID: joystickProductForID,
            joystickVersionForID: joystickVersionForID,
            joystickNameForID: joystickNameForID,
            joystickGUIDForID: joystickGUIDForID,
            guidToString: guidToString,
            addGamepadMapping: addGamepadMapping
        )
    }
}
