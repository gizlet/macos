import CryptoKit
import Foundation

/// Errors thrown when inspecting a Flattened Device Tree (`.dtb`) blob.
public enum FDTError: Error, Equatable, LocalizedError, Sendable {
    case tooLarge(Int)
    case truncated
    case invalidMagic(UInt32)
    case unsupportedVersion(version: UInt32, lastCompatible: UInt32)
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .tooLarge(let size):
            "DTB exceeds the \(FDTInspector.maxDTBSize) byte limit (\(size) bytes)"
        case .truncated:
            "DTB is truncated"
        case .invalidMagic(let magic):
            String(format: "Not a Flattened Device Tree (magic 0x%08x)", magic)
        case .unsupportedVersion(let version, let lastComp):
            "Unsupported FDT version \(version) (last compatible \(lastComp))"
        case .malformed(let detail):
            "Malformed FDT: \(detail)"
        }
    }
}

/// A decoded GPIO specifier from a Device Tree property.
public struct FDTGPIOSpec: Equatable, Hashable, Sendable {
    /// Controller bank label, e.g. `"GPIO3"`, `"GPIO2"`, `"GPIO0"`, or `"phandle(0x12)"`.
    public var bank: String
    /// Pin index within the controller (0...31 on Rockchip PX30/RK3326).
    public var pin: UInt32
    /// Whether bit 0 of the GPIO flags cell marks active-low polarity.
    public var activeLow: Bool

    public init(bank: String, pin: UInt32, activeLow: Bool) {
        self.bank = bank
        self.pin = pin
        self.activeLow = activeLow
    }

    /// Rockchip-style pin identifier when `bank` is `GPIO<n>` and `pin < 32`, e.g. `GPIO3_PD3`.
    public var pinName: String {
        if bank.hasPrefix("GPIO"), pin < 32 {
            let ports = ["A", "B", "C", "D"]
            return "\(bank)_P\(ports[Int(pin / 8)])\(pin % 8)"
        }
        return "\(bank)_\(pin)"
    }

    public var polarity: String { activeLow ? "LOW" : "HIGH" }

    /// Compact summary representation, e.g. `GPIO3_PD3(LOW)`.
    public var summary: String { "\(pinName)(\(polarity))" }
}

/// A resolved regulator phandle referenced by a panel power-supply property.
public struct FDTPowerSupply: Equatable, Sendable {
    public var propertyName: String
    public var nodeName: String
    public var regulatorName: String?
    public var gpio: FDTGPIOSpec?
    public var minMillivolts: UInt32?
    public var maxMillivolts: UInt32?

    public init(propertyName: String, nodeName: String, regulatorName: String? = nil,
                gpio: FDTGPIOSpec? = nil, minMillivolts: UInt32? = nil, maxMillivolts: UInt32? = nil) {
        self.propertyName = propertyName
        self.nodeName = nodeName
        self.regulatorName = regulatorName
        self.gpio = gpio
        self.minMillivolts = minMillivolts
        self.maxMillivolts = maxMillivolts
    }

    public var voltageText: String? {
        switch (minMillivolts, maxMillivolts) {
        case let (lo?, hi?) where lo == hi: "\(lo)mV"
        case let (lo?, hi?): "\(lo)-\(hi)mV"
        case let (lo?, nil): "\(lo)mV"
        case let (nil, hi?): "\(hi)mV"
        case (nil, nil): nil
        }
    }

    /// Compact summary, e.g. `&vcc18_lcd0(GPIO3_PA3 HIGH)` or `&LDO_REG8(3300mV)`.
    public var summary: String {
        let label = regulatorName ?? nodeName
        var details: [String] = []
        if let gpio {
            details.append("\(gpio.pinName) \(gpio.polarity)")
        }
        if details.isEmpty, let voltageText {
            details.append(voltageText)
        }
        if details.isEmpty {
            return "&\(label)"
        }
        return "&\(label)(\(details.joined(separator: " ")))"
    }
}

/// Summary of a MIPI DSI panel initialization sequence (`panel-init-sequence` or `panel_description`).
public struct FDTPanelInitSequence: Equatable, Sendable {
    public var byteLength: Int
    public var commandCount: Int
    public var firstCommandHex: String?
    public var normalizedSHA256: String

    public init(byteLength: Int, commandCount: Int, firstCommandHex: String?, normalizedSHA256: String) {
        self.byteLength = byteLength
        self.commandCount = commandCount
        self.firstCommandHex = firstCommandHex
        self.normalizedSHA256 = normalizedSHA256
    }

    /// Compact summary, e.g. `370B/24cmds first=b9f11283 norm_sha256=34cf191188f5`.
    public var summary: String {
        var parts = ["\(byteLength)B/\(commandCount)cmds"]
        if let firstCommandHex, !firstCommandHex.isEmpty {
            parts.append("first=\(firstCommandHex)")
        }
        parts.append("norm_sha256=\(normalizedSHA256.prefix(12))")
        return parts.joined(separator: " ")
    }
}

/// Primary display timing mode from `display-timings` or `panel_description`.
public struct FDTDisplayTiming: Equatable, Sendable {
    public var hactive: UInt32
    public var vactive: UInt32
    public var clockKHz: UInt32
    public var hfrontPorch: UInt32
    public var hsyncLen: UInt32
    public var hbackPorch: UInt32
    public var vfrontPorch: UInt32
    public var vsyncLen: UInt32
    public var vbackPorch: UInt32

    public init(hactive: UInt32, vactive: UInt32, clockKHz: UInt32,
                hfrontPorch: UInt32, hsyncLen: UInt32, hbackPorch: UInt32,
                vfrontPorch: UInt32, vsyncLen: UInt32, vbackPorch: UInt32) {
        self.hactive = hactive
        self.vactive = vactive
        self.clockKHz = clockKHz
        self.hfrontPorch = hfrontPorch
        self.hsyncLen = hsyncLen
        self.hbackPorch = hbackPorch
        self.vfrontPorch = vfrontPorch
        self.vsyncLen = vsyncLen
        self.vbackPorch = vbackPorch
    }

    /// Compact summary, e.g. `640x480@30000k H:150,40,135 V:20,6,12`.
    public var summary: String {
        "\(hactive)x\(vactive)@\(clockKHz)k H:\(hfrontPorch),\(hsyncLen),\(hbackPorch) V:\(vfrontPorch),\(vsyncLen),\(vbackPorch)"
    }
}

/// Voltage bounds of a PMIC regulator node (such as `LDO_REG7` or `LDO_REG8`).
public struct FDTRegulatorVoltage: Equatable, Sendable {
    public var nodeName: String
    public var regulatorName: String?
    public var minMillivolts: UInt32?
    public var maxMillivolts: UInt32?

    public init(nodeName: String, regulatorName: String? = nil, minMillivolts: UInt32? = nil, maxMillivolts: UInt32? = nil) {
        self.nodeName = nodeName
        self.regulatorName = regulatorName
        self.minMillivolts = minMillivolts
        self.maxMillivolts = maxMillivolts
    }

    public var summary: String? {
        switch (minMillivolts, maxMillivolts) {
        case let (lo?, hi?) where lo == hi: "\(lo)mV"
        case let (lo?, hi?): "\(lo)-\(hi)mV"
        case let (lo?, nil): "\(lo)mV"
        case let (nil, hi?): "\(hi)mV"
        case (nil, nil): nil
        }
    }

    /// Regulator name combined with voltage range when present, e.g. `vcc_wifi(3300mV)`.
    public var namedSummary: String? {
        switch (regulatorName?.isEmpty == false ? regulatorName : nil, summary) {
        case let (name?, volt?): "\(name)(\(volt))"
        case let (name?, nil): name
        case let (nil, volt?): volt
        case (nil, nil): nil
        }
    }
}

/// Status and mode of an RK3326/PX30 USB controller node (`usb@ff300000`, `ff340000`, `ff350000`).
public struct FDTUSBControllerInfo: Equatable, Sendable {
    public var label: String
    public var nodeName: String
    public var status: String
    public var drMode: String?
    public var vbusSupply: String?

    public init(label: String, nodeName: String, status: String = "okay", drMode: String? = nil, vbusSupply: String? = nil) {
        self.label = label
        self.nodeName = nodeName
        self.status = status
        self.drMode = drMode
        self.vbusSupply = vbusSupply
    }

    public var isEnabled: Bool {
        let lower = status.lowercased()
        return lower == "okay" || lower == "ok"
    }

    /// Compact summary, e.g. `usb20_otg(host)`, `usb20_otg(host,vbus=vcc_host)`, or `usb_ehci(okay)`.
    public var summary: String {
        guard isEnabled else { return "\(label)(\(status))" }
        var parts: [String] = []
        if let drMode, !drMode.isEmpty {
            parts.append(drMode)
        }
        if let vbusSupply, !vbusSupply.isEmpty {
            parts.append("vbus=\(vbusSupply)")
        }
        if parts.isEmpty {
            return "\(label)(okay)"
        }
        return "\(label)(\(parts.joined(separator: ",")))"
    }
}

/// Analog stick multiplexer and axis inversion configuration from `joypad`.
public struct FDTJoypadInfo: Equatable, Sendable {
    public var amuxEnableGPIO: FDTGPIOSpec?
    public var amuxChannelMapping: [UInt32]
    public var invertAbsX: Bool
    public var invertAbsY: Bool
    public var invertAbsRX: Bool
    public var invertAbsRY: Bool

    public init(amuxEnableGPIO: FDTGPIOSpec? = nil, amuxChannelMapping: [UInt32] = [],
                invertAbsX: Bool = false, invertAbsY: Bool = false,
                invertAbsRX: Bool = false, invertAbsRY: Bool = false) {
        self.amuxEnableGPIO = amuxEnableGPIO
        self.amuxChannelMapping = amuxChannelMapping
        self.invertAbsX = invertAbsX
        self.invertAbsY = invertAbsY
        self.invertAbsRX = invertAbsRX
        self.invertAbsRY = invertAbsRY
    }
}

/// External speaker amplifier configuration detected in the Device Tree.
public struct FDTSpeakerAmpInfo: Equatable, Sendable {
    public var hasExternalAmplifier: Bool
    public var spkControlGPIO: FDTGPIOSpec?
    public var source: String?

    public init(hasExternalAmplifier: Bool = false, spkControlGPIO: FDTGPIOSpec? = nil, source: String? = nil) {
        self.hasExternalAmplifier = hasExternalAmplifier
        self.spkControlGPIO = spkControlGPIO
        self.source = source
    }

    public var summary: String {
        guard hasExternalAmplifier else { return "no" }
        if let gpio = spkControlGPIO {
            return "yes(\(gpio.pinName) \(gpio.polarity))"
        }
        return "yes"
    }
}

/// Hardware summary extracted read-only from a Flattened Device Tree (v17) binary.
public struct FDTInspection: Equatable, Sendable {
    public var fileName: String
    public var byteSize: Int
    public var sha256: String
    public var model: String?
    public var compatible: [String]
    public var panelCompatible: [String]
    public var panelResetGPIO: FDTGPIOSpec?
    public var panelEnableGPIO: FDTGPIOSpec?
    public var panelPowerSupply: FDTPowerSupply?
    public var panelPowerSupplies: [FDTPowerSupply]
    public var panelInitSequence: FDTPanelInitSequence?
    public var displayTiming: FDTDisplayTiming?
    public var pmicCompatible: [String]
    public var ldoReg7: FDTRegulatorVoltage?
    public var ldoReg8: FDTRegulatorVoltage?
    public var ldoReg9: FDTRegulatorVoltage?
    public var wifiRegulators: [FDTPowerSupply]
    public var usbControllers: [FDTUSBControllerInfo]
    public var joypad: FDTJoypadInfo?
    public var speakerAmp: FDTSpeakerAmpInfo

    public init(fileName: String, byteSize: Int, sha256: String,
                model: String? = nil, compatible: [String] = [],
                panelCompatible: [String] = [], panelResetGPIO: FDTGPIOSpec? = nil,
                panelEnableGPIO: FDTGPIOSpec? = nil, panelPowerSupply: FDTPowerSupply? = nil,
                panelPowerSupplies: [FDTPowerSupply] = [], panelInitSequence: FDTPanelInitSequence? = nil,
                displayTiming: FDTDisplayTiming? = nil, pmicCompatible: [String] = [],
                ldoReg7: FDTRegulatorVoltage? = nil, ldoReg8: FDTRegulatorVoltage? = nil,
                ldoReg9: FDTRegulatorVoltage? = nil, wifiRegulators: [FDTPowerSupply] = [],
                usbControllers: [FDTUSBControllerInfo] = [],
                joypad: FDTJoypadInfo? = nil, speakerAmp: FDTSpeakerAmpInfo = FDTSpeakerAmpInfo()) {
        self.fileName = fileName
        self.byteSize = byteSize
        self.sha256 = sha256
        self.model = model
        self.compatible = compatible
        self.panelCompatible = panelCompatible
        self.panelResetGPIO = panelResetGPIO
        self.panelEnableGPIO = panelEnableGPIO
        self.panelPowerSupply = panelPowerSupply
        self.panelPowerSupplies = panelPowerSupplies
        self.panelInitSequence = panelInitSequence
        self.displayTiming = displayTiming
        self.pmicCompatible = pmicCompatible
        self.ldoReg7 = ldoReg7
        self.ldoReg8 = ldoReg8
        self.ldoReg9 = ldoReg9
        self.wifiRegulators = wifiRegulators
        self.usbControllers = usbControllers
        self.joypad = joypad
        self.speakerAmp = speakerAmp
    }

    /// Formats concise multi-line lines for the `GIZLET BOOT LOG v2` clipboard summary.
    public func summaryLines(index: Int) -> [String] {
        var lines: [String] = [
            "dtb[\(index)]=\(fileName) size=\(byteSize) sha256=\(sha256.prefix(12))"
        ]
        if let model, !model.isEmpty {
            lines.append("  model=\(model)")
        } else if !compatible.isEmpty {
            lines.append("  compat=\(compatible.joined(separator: ","))")
        }

        var panelParts: [String] = []
        if let rst = panelResetGPIO { panelParts.append("panel_reset=\(rst.summary)") }
        if let en = panelEnableGPIO { panelParts.append("panel_enable=\(en.summary)") }
        if let sup = panelPowerSupply { panelParts.append("power_supply=\(sup.summary)") }
        if let ldo7 = ldoReg7?.summary { panelParts.append("ldo7=\(ldo7)") }
        if let ldo8 = ldoReg8?.summary { panelParts.append("ldo8=\(ldo8)") }
        if let ldo9 = ldoReg9?.namedSummary { panelParts.append("ldo9=\(ldo9)") }
        if !panelParts.isEmpty {
            lines.append("  " + panelParts.joined(separator: " "))
        }

        if let seq = panelInitSequence {
            lines.append("  panel_seq=\(seq.summary)")
        }
        if let timing = displayTiming {
            lines.append("  timing=\(timing.summary)")
        }

        var miscParts: [String] = []
        if let joypad {
            if let amux = joypad.amuxEnableGPIO {
                miscParts.append("joypad_amux_en=\(amux.pinName)(\(amux.polarity))")
            }
            if !joypad.amuxChannelMapping.isEmpty {
                miscParts.append("map=\(joypad.amuxChannelMapping.map(String.init).joined(separator: ","))")
            }
            var inverts: [String] = []
            if joypad.invertAbsX { inverts.append("x") }
            if joypad.invertAbsY { inverts.append("y") }
            if joypad.invertAbsRX { inverts.append("rx") }
            if joypad.invertAbsRY { inverts.append("ry") }
            if !inverts.isEmpty {
                miscParts.append("invert=\(inverts.joined(separator: ","))")
            }
        }
        if let pmic = pmicCompatible.first {
            miscParts.append("pmic=\(pmic)")
        }
        miscParts.append("ext_amp=\(speakerAmp.summary)")
        if !miscParts.isEmpty {
            lines.append("  " + miscParts.joined(separator: " "))
        }
        var usbParts: [String] = []
        if !usbControllers.isEmpty {
            usbParts.append("usb=\(usbControllers.map(\.summary).joined(separator: ","))")
        }
        if !wifiRegulators.isEmpty {
            usbParts.append("wifi_reg=\(wifiRegulators.map(\.summary).joined(separator: ","))")
        }
        if !usbParts.isEmpty {
            lines.append("  " + usbParts.joined(separator: " "))
        }
        return lines
    }
}

/// Bounds-checked, read-only Flattened Device Tree (v17) parser tailored for
/// RK3326 / PX30 / R36 handheld DTBs (`emmc-*.dtb` and stock card `*.dtb`).
public enum FDTInspector {
    /// Hard upper limit on input DTB size (2 MiB).
    public static let maxDTBSize = 2 << 20

    private static let fdtMagic: UInt32 = 0xD00D_FEED
    private static let tokenBeginNode: UInt32 = 1
    private static let tokenEndNode: UInt32 = 2
    private static let tokenProp: UInt32 = 3
    private static let tokenNop: UInt32 = 4
    private static let tokenEnd: UInt32 = 9

    private static let headerSize = 40
    private static let maxNestingDepth = 64
    private static let maxNodeCount = 16_384
    private static let maxPropertyCount = 65_536
    private static let maxNameLength = 256

    /// Parses a DTB blob in memory without ever reading out of bounds.
    public static func inspect(data: Data, fileName: String = "device.dtb") throws -> FDTInspection {
        guard data.count <= maxDTBSize else { throw FDTError.tooLarge(data.count) }
        guard data.count >= headerSize else { throw FDTError.truncated }

        let bytes = [UInt8](data)
        let magic = readU32BE(bytes, at: 0)
        guard magic == fdtMagic else { throw FDTError.invalidMagic(magic) }

        let totalSizeU32 = readU32BE(bytes, at: 4)
        let offDtStructU32 = readU32BE(bytes, at: 8)
        let offDtStringsU32 = readU32BE(bytes, at: 12)
        let version = readU32BE(bytes, at: 20)
        let lastCompVersion = readU32BE(bytes, at: 24)
        let sizeDtStringsU32 = readU32BE(bytes, at: 32)
        let sizeDtStructU32 = readU32BE(bytes, at: 36)

        guard version >= 17, lastCompVersion <= 17 else {
            throw FDTError.unsupportedVersion(version: version, lastCompatible: lastCompVersion)
        }

        let totalSize = Int(totalSizeU32)
        guard totalSize >= headerSize, totalSize <= bytes.count else {
            throw FDTError.truncated
        }

        let structStart = Int(offDtStructU32)
        let structSize = Int(sizeDtStructU32)
        let stringsStart = Int(offDtStringsU32)
        let stringsSize = Int(sizeDtStringsU32)

        guard structStart >= headerSize, structStart % 4 == 0,
              structSize >= 0, structStart <= totalSize, structSize <= totalSize - structStart,
              stringsStart >= headerSize, stringsSize >= 0,
              stringsStart <= totalSize, stringsSize <= totalSize - stringsStart else {
            throw FDTError.malformed("header offsets exceed total size")
        }

        let structEnd = structStart + structSize
        let stringsEnd = stringsStart + stringsSize
        let nodes = try parseTree(bytes: bytes, structStart: structStart, structEnd: structEnd,
                                  stringsStart: stringsStart, stringsEnd: stringsEnd)

        return extract(nodes: nodes, data: data, fileName: fileName)
    }

    // MARK: - Internal Tree Representation

    private struct Node {
        var name: String
        var path: String
        var parent: Int?
        var children: [Int] = []
        var properties: [String: Data] = [:]

        var isDisabled: Bool {
            guard let status = string("status")?.lowercased() else { return false }
            return status == "disabled" || status == "fail" || status.hasPrefix("fail-")
        }

        func string(_ key: String) -> String? {
            guard let raw = properties[key], !raw.isEmpty else { return nil }
            let trimmed = raw.prefix { $0 != 0 }
            let decoded = String(decoding: trimmed, as: UTF8.self)
            return decoded.isEmpty ? nil : decoded
        }

        func stringList(_ key: String) -> [String] {
            guard let raw = properties[key], !raw.isEmpty else { return [] }
            var list: [String] = []
            var start = raw.startIndex
            while start < raw.endIndex {
                let end = raw[start...].firstIndex(of: 0) ?? raw.endIndex
                if end > start {
                    list.append(String(decoding: raw[start..<end], as: UTF8.self))
                }
                if end == raw.endIndex { break }
                start = raw.index(after: end)
            }
            return list
        }

        func u32BE(_ key: String) -> UInt32? {
            guard let raw = properties[key], raw.count >= 4 else { return nil }
            return raw.u32BE(0)
        }

        func u32ArrayBE(_ key: String) -> [UInt32] {
            guard let raw = properties[key], raw.count >= 4 else { return [] }
            let count = raw.count / 4
            return (0..<count).map { raw.u32BE($0 * 4) }
        }
    }

    private static func parseTree(bytes: [UInt8], structStart: Int, structEnd: Int,
                                  stringsStart: Int, stringsEnd: Int) throws -> [Node] {
        var nodes: [Node] = []
        var stack: [Int] = []
        var cursor = structStart
        var propertyCount = 0
        var sawEnd = false

        while cursor < structEnd {
            guard structEnd - cursor >= 4 else { throw FDTError.truncated }
            let token = readU32BE(bytes, at: cursor)
            cursor += 4

            switch token {
            case tokenBeginNode:
                if stack.isEmpty && !nodes.isEmpty {
                    throw FDTError.malformed("multiple root nodes")
                }
                guard stack.count < maxNestingDepth else {
                    throw FDTError.malformed("node nesting exceeds \(maxNestingDepth)")
                }
                guard nodes.count < maxNodeCount else {
                    throw FDTError.malformed("node count exceeds \(maxNodeCount)")
                }
                let (name, nextCursor) = try readCStringAligned(bytes, from: cursor, limit: structEnd)
                cursor = nextCursor

                let parentIndex = stack.last
                let path: String
                if let parentIndex {
                    let parentPath = nodes[parentIndex].path
                    path = parentPath == "/" ? "/\(name)" : "\(parentPath)/\(name)"
                } else {
                    path = name.isEmpty ? "/" : "/\(name)"
                }
                let newIndex = nodes.count
                nodes.append(Node(name: name, path: path, parent: parentIndex))
                if let parentIndex {
                    nodes[parentIndex].children.append(newIndex)
                }
                stack.append(newIndex)

            case tokenEndNode:
                guard !stack.isEmpty else {
                    throw FDTError.malformed("unexpected FDT_END_NODE")
                }
                stack.removeLast()

            case tokenProp:
                guard let currentIndex = stack.last else {
                    throw FDTError.malformed("property outside node")
                }
                propertyCount += 1
                guard propertyCount <= maxPropertyCount else {
                    throw FDTError.malformed("property count exceeds \(maxPropertyCount)")
                }
                guard structEnd - cursor >= 8 else { throw FDTError.truncated }
                let lenU32 = readU32BE(bytes, at: cursor)
                let nameOffU32 = readU32BE(bytes, at: cursor + 4)
                cursor += 8

                let len = Int(lenU32)
                let rem = structEnd - cursor
                guard len >= 0, len <= rem else { throw FDTError.truncated }
                let pad = (4 - (len & 3)) & 3
                guard pad <= rem - len else { throw FDTError.truncated }

                let nameOff = Int(nameOffU32)
                guard nameOff >= 0, nameOff < stringsEnd - stringsStart else {
                    throw FDTError.malformed("property name offset out of range")
                }
                let propName = try readCString(bytes, from: stringsStart + nameOff, limit: stringsEnd)
                let value = len == 0 ? Data() : Data(bytes[cursor..<(cursor + len)])
                cursor += len + pad
                nodes[currentIndex].properties[propName] = value

            case tokenNop:
                continue

            case tokenEnd:
                sawEnd = true
                cursor = structEnd

            default:
                throw FDTError.malformed(String(format: "unknown FDT token 0x%08x", token))
            }
        }

        guard sawEnd else { throw FDTError.truncated }
        guard stack.isEmpty else { throw FDTError.malformed("unclosed FDT node") }
        guard !nodes.isEmpty else { throw FDTError.malformed("empty FDT") }
        return nodes
    }

    // MARK: - Extraction

    private static func extract(nodes: [Node], data: Data, fileName: String) -> FDTInspection {
        var phandleMap: [UInt32: Int] = [:]
        var pathMap: [String: Int] = [:]
        for (index, node) in nodes.enumerated() {
            pathMap[node.path] = index
            if let ph = node.u32BE("phandle") {
                phandleMap[ph] = index
            }
            if let lph = node.u32BE("linux,phandle"), phandleMap[lph] == nil {
                phandleMap[lph] = index
            }
        }

        let gpioBankMap = buildGPIOBankMap(nodes: nodes, pathMap: pathMap)
        let root = nodes[0]
        let model = root.string("model")
        let compatible = root.stringList("compatible")

        // Panel
        var panelCompatible: [String] = []
        var panelReset: FDTGPIOSpec?
        var panelEnable: FDTGPIOSpec?
        var panelSupplies: [FDTPowerSupply] = []
        var panelSeq: FDTPanelInitSequence?
        var displayTiming: FDTDisplayTiming?

        if let panelIndex = findPanelNode(nodes: nodes) {
            let panel = nodes[panelIndex]
            panelCompatible = panel.stringList("compatible")
            panelReset = parseGPIO(panel.properties["reset-gpios"] ?? panel.properties["reset-gpio"], gpioBankMap: gpioBankMap)
            panelEnable = parseGPIO(panel.properties["enable-gpios"] ?? panel.properties["enable-gpio"], gpioBankMap: gpioBankMap)
            panelSupplies = extractPowerSupplies(panel: panel, nodes: nodes, phandleMap: phandleMap, gpioBankMap: gpioBankMap)
            panelSeq = extractPanelInitSequence(panel: panel)
            displayTiming = extractDisplayTiming(panelIndex: panelIndex, nodes: nodes, phandleMap: phandleMap)
        }

        let primarySupply = panelSupplies.first(where: { $0.gpio != nil }) ?? panelSupplies.first

        // PMIC & LDO_REG7 / LDO_REG8 / LDO_REG9
        let pmicIndex = findPMICNode(nodes: nodes)
        let pmicCompatible = pmicIndex.map { nodes[$0].stringList("compatible") } ?? []
        let ldoReg7 = findRegulatorVoltage(named: "LDO_REG7", pmicIndex: pmicIndex, nodes: nodes)
        let ldoReg8 = findRegulatorVoltage(named: "LDO_REG8", pmicIndex: pmicIndex, nodes: nodes)
        let ldoReg9 = findRegulatorVoltage(named: "LDO_REG9", pmicIndex: pmicIndex, nodes: nodes)

        // Wi-Fi / VBUS fixed regulators and USB controllers
        let wifiRegulators = extractWifiVbusRegulators(nodes: nodes, gpioBankMap: gpioBankMap)
        let usbControllers = extractUSBControllers(nodes: nodes, phandleMap: phandleMap)

        // Joypad
        let joypad = extractJoypad(nodes: nodes, gpioBankMap: gpioBankMap)

        // Speaker amplifier
        let speakerAmp = extractSpeakerAmp(nodes: nodes, phandleMap: phandleMap, gpioBankMap: gpioBankMap)

        return FDTInspection(
            fileName: fileName,
            byteSize: data.count,
            sha256: GizletCore.sha256(of: data),
            model: model,
            compatible: compatible,
            panelCompatible: panelCompatible,
            panelResetGPIO: panelReset,
            panelEnableGPIO: panelEnable,
            panelPowerSupply: primarySupply,
            panelPowerSupplies: panelSupplies,
            panelInitSequence: panelSeq,
            displayTiming: displayTiming,
            pmicCompatible: pmicCompatible,
            ldoReg7: ldoReg7,
            ldoReg8: ldoReg8,
            ldoReg9: ldoReg9,
            wifiRegulators: wifiRegulators,
            usbControllers: usbControllers,
            joypad: joypad,
            speakerAmp: speakerAmp
        )
    }

    private static func buildGPIOBankMap(nodes: [Node], pathMap: [String: Int]) -> [UInt32: String] {
        var map: [UInt32: String] = [:]

        // 1. Resolve /aliases gpio0..gpio7
        if let aliasesIndex = pathMap["/aliases"] {
            let aliases = nodes[aliasesIndex]
            for (key, _) in aliases.properties where key.hasPrefix("gpio") {
                let suffix = key.dropFirst(4)
                guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber),
                      let targetPath = aliases.string(key),
                      let targetIndex = pathMap[targetPath] else { continue }
                let bank = "GPIO\(suffix)"
                if let ph = nodes[targetIndex].u32BE("phandle") { map[ph] = bank }
                if let lph = nodes[targetIndex].u32BE("linux,phandle") { map[lph] = bank }
            }
        }

        // 2. Fallback to known PX30/RK3326 GPIO controller unit addresses and node names
        let rk3326Banks: [String: String] = [
            "ff040000": "GPIO0",
            "ff250000": "GPIO1",
            "ff260000": "GPIO2",
            "ff270000": "GPIO3",
        ]

        for node in nodes {
            let isGPIOController = node.properties["gpio-controller"] != nil
                || node.name.hasPrefix("gpio@")
                || node.name.hasPrefix("gpio0")
                || node.name.hasPrefix("gpio1")
                || node.name.hasPrefix("gpio2")
                || node.name.hasPrefix("gpio3")
            guard isGPIOController else { continue }

            let phandles = [node.u32BE("phandle"), node.u32BE("linux,phandle")].compactMap { $0 }
            guard !phandles.isEmpty else { continue }
            if phandles.allSatisfy({ map[$0] != nil }) { continue }

            let bank: String
            if let at = node.name.firstIndex(of: "@") {
                let addr = String(node.name[node.name.index(after: at)...]).lowercased()
                let prefix = String(node.name[..<at]).lowercased()
                if let mapped = rk3326Banks[addr] {
                    bank = mapped
                } else if prefix.hasPrefix("gpio"), prefix.count > 4, prefix.dropFirst(4).allSatisfy(\.isNumber) {
                    bank = "GPIO\(prefix.dropFirst(4))"
                } else {
                    bank = node.name
                }
            } else if node.name.lowercased().hasPrefix("gpio"), node.name.count > 4,
                      node.name.dropFirst(4).allSatisfy(\.isNumber) {
                bank = "GPIO\(node.name.dropFirst(4))"
            } else {
                bank = node.name
            }

            for ph in phandles where map[ph] == nil {
                map[ph] = bank
            }
        }

        return map
    }

    private static func parseGPIO(_ data: Data?, gpioBankMap: [UInt32: String]) -> FDTGPIOSpec? {
        guard let data, data.count >= 8 else { return nil }
        let phandle = data.u32BE(0)
        let pin = data.u32BE(4)
        let activeLow = data.count >= 12 ? (data.u32BE(8) & 1) != 0 : false
        let bank = gpioBankMap[phandle] ?? String(format: "phandle(0x%x)", phandle)
        return FDTGPIOSpec(bank: bank, pin: pin, activeLow: activeLow)
    }

    /// Decodes a `regulator-fixed` GPIO specifier per the Linux DT binding:
    /// `enable-active-high` controls polarity (defaulting to active-low); the
    /// third GPIO specifier cell does not override it.
    private static func parseFixedRegulatorGPIO(_ node: Node, gpioBankMap: [UInt32: String]) -> FDTGPIOSpec? {
        guard let data = node.properties["gpio"] ?? node.properties["gpios"], data.count >= 8 else {
            return nil
        }
        let phandle = data.u32BE(0)
        let pin = data.u32BE(4)
        let enableActiveHigh = node.properties["enable-active-high"] != nil
        let bank = gpioBankMap[phandle] ?? String(format: "phandle(0x%x)", phandle)
        return FDTGPIOSpec(bank: bank, pin: pin, activeLow: !enableActiveHigh)
    }

    private static func findPanelNode(nodes: [Node]) -> Int? {
        // Score candidate panel nodes so enabled dsi/panel@0 with init sequence wins cleanly.
        var best: (index: Int, score: Int)?
        for (index, node) in nodes.enumerated() where index > 0 {
            let lowerName = node.name.lowercased()
            let looksLikePanel = lowerName == "panel@0"
                || lowerName == "panel"
                || lowerName.hasPrefix("panel@")
                || node.properties["panel-init-sequence"] != nil
                || node.properties["panel_description"] != nil
            guard looksLikePanel else { continue }

            var score = 0
            if !node.isDisabled { score += 100 }
            if lowerName == "panel@0" { score += 40 }
            if node.path.lowercased().contains("/dsi") { score += 30 }
            if node.properties["panel-init-sequence"] != nil || node.properties["panel_description"] != nil { score += 20 }
            if node.properties["reset-gpios"] != nil || node.properties["reset-gpio"] != nil { score += 10 }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }

    private static func extractPowerSupplies(panel: Node, nodes: [Node], phandleMap: [UInt32: Int],
                                             gpioBankMap: [UInt32: String]) -> [FDTPowerSupply] {
        let supplyProps = ["power-supply", "vdd-supply", "vcc-supply", "iovcc-supply"]
        var result: [FDTPowerSupply] = []
        for propName in supplyProps {
            guard let phandle = panel.u32BE(propName), let targetIndex = phandleMap[phandle] else { continue }
            let target = nodes[targetIndex]
            let gpio = parseFixedRegulatorGPIO(target, gpioBankMap: gpioBankMap)
            let minMV = target.u32BE("regulator-min-microvolt").map { $0 / 1000 }
            let maxMV = target.u32BE("regulator-max-microvolt").map { $0 / 1000 }
            result.append(FDTPowerSupply(
                propertyName: propName,
                nodeName: target.name,
                regulatorName: target.string("regulator-name"),
                gpio: gpio,
                minMillivolts: minMV,
                maxMillivolts: maxMV
            ))
        }
        return result
    }

    private static func extractPanelInitSequence(panel: Node) -> FDTPanelInitSequence? {
        if let raw = panel.properties["panel-init-sequence"], !raw.isEmpty {
            return parseBinaryPanelInitSequence(raw)
        }
        let desc = panel.stringList("panel_description")
        if !desc.isEmpty {
            return parsePanelDescriptionSequence(desc)
        }
        return nil
    }

    private static func parseBinaryPanelInitSequence(_ raw: Data) -> FDTPanelInitSequence {
        let bytes = [UInt8](raw)
        var offset = 0
        var commandCount = 0
        var firstHex: String?
        var normalized = Data()
        var clean = true

        while offset < bytes.count {
            guard offset + 3 <= bytes.count else {
                clean = false
                break
            }
            let waitMS = bytes[offset + 1]
            let payloadLen = Int(bytes[offset + 2])
            guard payloadLen > 0, offset + 3 + payloadLen <= bytes.count else {
                clean = false
                break
            }
            let payload = bytes[(offset + 3)..<(offset + 3 + payloadLen)]
            if firstHex == nil {
                firstHex = payload.map { String(format: "%02x", $0) }.joined()
            }
            let normType: UInt8 = payloadLen == 1 ? 0x05 : (payloadLen == 2 ? 0x15 : 0x39)
            normalized.append(contentsOf: [normType, waitMS, UInt8(payloadLen)])
            normalized.append(contentsOf: payload)
            commandCount += 1
            offset += 3 + payloadLen
        }

        let digestInput = (clean && commandCount > 0) ? normalized : raw
        return FDTPanelInitSequence(
            byteLength: raw.count,
            commandCount: commandCount,
            firstCommandHex: firstHex,
            normalizedSHA256: GizletCore.sha256(of: digestInput)
        )
    }

    private static func parsePanelDescriptionSequence(_ lines: [String]) -> FDTPanelInitSequence? {
        var commandCount = 0
        var firstHex: String?
        var normalized = Data()

        for line in lines where line.hasPrefix("I seq=") {
            let body = line.dropFirst("I seq=".count)
            let parts = body.split(separator: " ")
            guard let hexPart = parts.first, let payload = decodeHexBytes(hexPart), !payload.isEmpty, payload.count <= 255 else {
                continue
            }
            var waitMS: UInt8 = 0
            for part in parts.dropFirst() where part.hasPrefix("wait=") {
                if let val = UInt8(part.dropFirst("wait=".count), radix: 16) {
                    waitMS = val
                }
            }
            if firstHex == nil {
                firstHex = String(hexPart).lowercased()
            }
            let normType: UInt8 = payload.count == 1 ? 0x05 : (payload.count == 2 ? 0x15 : 0x39)
            normalized.append(contentsOf: [normType, waitMS, UInt8(payload.count)])
            normalized.append(contentsOf: payload)
            commandCount += 1
        }

        guard commandCount > 0 else { return nil }
        return FDTPanelInitSequence(
            byteLength: normalized.count,
            commandCount: commandCount,
            firstCommandHex: firstHex,
            normalizedSHA256: GizletCore.sha256(of: normalized)
        )
    }

    private static func extractDisplayTiming(panelIndex: Int, nodes: [Node], phandleMap: [UInt32: Int]) -> FDTDisplayTiming? {
        let panel = nodes[panelIndex]

        // 1. display-timings subnode (preferring native-mode phandle)
        if let timingsIndex = panel.children.first(where: { nodes[$0].name == "display-timings" }) {
            let timingsNode = nodes[timingsIndex]
            if let nativePhandle = timingsNode.u32BE("native-mode"),
               let nativeIndex = phandleMap[nativePhandle],
               let timing = parseTimingNode(nodes[nativeIndex]) {
                return timing
            }
            for childIndex in timingsNode.children {
                if let timing = parseTimingNode(nodes[childIndex]) {
                    return timing
                }
            }
        }

        // 2. Direct panel-timing subnode
        if let directIndex = panel.children.first(where: { nodes[$0].name == "panel-timing" }),
           let timing = parseTimingNode(nodes[directIndex]) {
            return timing
        }

        // 3. ROCKNIX / Gizlet panel_description "M clock=... horizontal=... vertical=..."
        let desc = panel.stringList("panel_description")
        let modeLines = desc.filter { $0.hasPrefix("M ") }
        let chosen = modeLines.first(where: { $0.contains("default=1") }) ?? modeLines.first
        if let chosen, let timing = parsePanelDescriptionMode(chosen) {
            return timing
        }

        return nil
    }

    private static func parseTimingNode(_ node: Node) -> FDTDisplayTiming? {
        guard let hactive = node.u32BE("hactive"),
              let vactive = node.u32BE("vactive"),
              let clockHz = node.u32BE("clock-frequency") else { return nil }
        return FDTDisplayTiming(
            hactive: hactive,
            vactive: vactive,
            clockKHz: clockHz / 1000,
            hfrontPorch: node.u32BE("hfront-porch") ?? 0,
            hsyncLen: node.u32BE("hsync-len") ?? 0,
            hbackPorch: node.u32BE("hback-porch") ?? 0,
            vfrontPorch: node.u32BE("vfront-porch") ?? 0,
            vsyncLen: node.u32BE("vsync-len") ?? 0,
            vbackPorch: node.u32BE("vback-porch") ?? 0
        )
    }

    private static func parsePanelDescriptionMode(_ line: String) -> FDTDisplayTiming? {
        var clockKHz: UInt32?
        var horiz: [UInt32] = []
        var vert: [UInt32] = []
        for token in line.split(separator: " ").dropFirst() {
            if token.hasPrefix("clock=") {
                clockKHz = UInt32(token.dropFirst("clock=".count))
            } else if token.hasPrefix("horizontal=") {
                horiz = token.dropFirst("horizontal=".count).split(separator: ",").compactMap { UInt32($0) }
            } else if token.hasPrefix("vertical=") {
                vert = token.dropFirst("vertical=".count).split(separator: ",").compactMap { UInt32($0) }
            }
        }
        guard let clockKHz, horiz.count >= 4, vert.count >= 4 else { return nil }
        return FDTDisplayTiming(
            hactive: horiz[0], vactive: vert[0], clockKHz: clockKHz,
            hfrontPorch: horiz[1], hsyncLen: horiz[2], hbackPorch: horiz[3],
            vfrontPorch: vert[1], vsyncLen: vert[2], vbackPorch: vert[3]
        )
    }

    private static func findPMICNode(nodes: [Node]) -> Int? {
        var best: (index: Int, score: Int)?
        for (index, node) in nodes.enumerated() where index > 0 {
            let lowerName = node.name.lowercased()
            let compat = node.stringList("compatible").map { $0.lowercased() }
            let isRKPMIC = compat.contains { $0.contains("rk817") || $0.contains("rk809") || $0.contains("rk808") || $0.contains("rk818") }
            guard lowerName == "pmic@20" || lowerName.hasPrefix("pmic@") || isRKPMIC else { continue }
            var score = 0
            if !node.isDisabled { score += 100 }
            if lowerName == "pmic@20" { score += 40 }
            if isRKPMIC { score += 30 }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        return best?.index
    }

    private static func findRegulatorVoltage(named targetName: String, pmicIndex: Int?, nodes: [Node]) -> FDTRegulatorVoltage? {
        let lowerTarget = targetName.lowercased()

        // Prefer descendants of the PMIC node first
        if let pmicIndex {
            var queue = nodes[pmicIndex].children
            var head = 0
            while head < queue.count {
                let idx = queue[head]
                head += 1
                let node = nodes[idx]
                if node.name.lowercased() == lowerTarget {
                    return parseRegulatorVoltage(node)
                }
                queue.append(contentsOf: node.children)
            }
        }

        // Fallback to anywhere in the tree
        for node in nodes where node.name.lowercased() == lowerTarget {
            return parseRegulatorVoltage(node)
        }
        return nil
    }

    private static func parseRegulatorVoltage(_ node: Node) -> FDTRegulatorVoltage {
        FDTRegulatorVoltage(
            nodeName: node.name,
            regulatorName: node.string("regulator-name"),
            minMillivolts: node.u32BE("regulator-min-microvolt").map { $0 / 1000 },
            maxMillivolts: node.u32BE("regulator-max-microvolt").map { $0 / 1000 }
        )
    }

    private static func extractWifiVbusRegulators(nodes: [Node], gpioBankMap: [UInt32: String]) -> [FDTPowerSupply] {
        var result: [FDTPowerSupply] = []
        var seen = Set<String>()
        for node in nodes where !node.isDisabled {
            let isFixed = node.stringList("compatible").contains { $0.caseInsensitiveCompare("regulator-fixed") == .orderedSame }
            guard isFixed else { continue }
            let regName = node.string("regulator-name")
            let haystack = "\(node.name) \(regName ?? "")".lowercased()
            let matches = haystack.contains("wifi")
                || haystack.contains("vcc_host")
                || haystack.contains("vbus")
                || haystack.contains("otg_switch")
                || haystack.contains("otg-switch")
            guard matches else { continue }
            let gpio = parseFixedRegulatorGPIO(node, gpioBankMap: gpioBankMap)
            let minMV = node.u32BE("regulator-min-microvolt").map { $0 / 1000 }
            let maxMV = node.u32BE("regulator-max-microvolt").map { $0 / 1000 }
            let supply = FDTPowerSupply(
                propertyName: "regulator-fixed",
                nodeName: node.name,
                regulatorName: regName,
                gpio: gpio,
                minMillivolts: minMV,
                maxMillivolts: maxMV
            )
            if seen.insert(supply.summary.lowercased()).inserted {
                result.append(supply)
            }
        }
        return result
    }

    private static func extractUSBControllers(nodes: [Node], phandleMap: [UInt32: Int]) -> [FDTUSBControllerInfo] {
        let targets: [(addr: String, label: String)] = [
            ("@ff300000", "usb20_otg"),
            ("@ff340000", "usb_ehci"),
            ("@ff350000", "usb_ohci"),
        ]
        var result: [FDTUSBControllerInfo] = []
        for target in targets {
            guard let node = nodes.first(where: { $0.name.lowercased().hasSuffix(target.addr) }) else { continue }
            let status = node.string("status") ?? "okay"
            let drMode = node.string("dr_mode")
            var vbusSupply: String?
            if let ph = node.u32BE("vbus-supply"), let regIdx = phandleMap[ph] {
                let reg = nodes[regIdx]
                vbusSupply = reg.string("regulator-name") ?? reg.name
            } else if let phyPh = node.u32BE("phys"), let phyIdx = phandleMap[phyPh],
                      let vbusPh = nodes[phyIdx].u32BE("vbus-supply"), let regIdx = phandleMap[vbusPh] {
                let reg = nodes[regIdx]
                vbusSupply = reg.string("regulator-name") ?? reg.name
            }
            result.append(FDTUSBControllerInfo(
                label: target.label,
                nodeName: node.name,
                status: status,
                drMode: drMode,
                vbusSupply: vbusSupply
            ))
        }
        return result
    }

    private static func extractJoypad(nodes: [Node], gpioBankMap: [UInt32: String]) -> FDTJoypadInfo? {
        var best: (index: Int, score: Int)?
        for (index, node) in nodes.enumerated() where index > 0 {
            let lowerName = node.name.lowercased()
            let compat = node.stringList("compatible").map { $0.lowercased() }
            let isJoypad = lowerName == "joypad"
                || lowerName.contains("joypad")
                || compat.contains { $0.contains("joypad") }
                || node.properties["amux-en-gpios"] != nil
                || node.properties["amux-channel-mapping"] != nil
            guard isJoypad else { continue }
            var score = 0
            if !node.isDisabled { score += 100 }
            if lowerName == "joypad" { score += 30 }
            if node.properties["amux-en-gpios"] != nil { score += 20 }
            if node.properties["amux-channel-mapping"] != nil { score += 10 }
            if best == nil || score > best!.score {
                best = (index, score)
            }
        }
        guard let idx = best?.index else { return nil }
        let node = nodes[idx]
        let amux = parseGPIO(node.properties["amux-en-gpios"] ?? node.properties["amux-en-gpio"], gpioBankMap: gpioBankMap)
        let mapping = node.u32ArrayBE("amux-channel-mapping")
        return FDTJoypadInfo(
            amuxEnableGPIO: amux,
            amuxChannelMapping: mapping,
            invertAbsX: node.properties["invert-absx"] != nil,
            invertAbsY: node.properties["invert-absy"] != nil,
            invertAbsRX: node.properties["invert-absrx"] != nil,
            invertAbsRY: node.properties["invert-absry"] != nil
        )
    }

    private static func extractSpeakerAmp(nodes: [Node], phandleMap: [UInt32: Int],
                                          gpioBankMap: [UInt32: String]) -> FDTSpeakerAmpInfo {
        // 1. Direct spk-ctl-gpios or use-ext-amplifier on any enabled node (Rockchip BSP / ArkOS)
        for node in nodes where !node.isDisabled {
            if let prop = node.properties["spk-ctl-gpios"] ?? node.properties["spk-ctl-gpio"],
               let gpio = parseGPIO(prop, gpioBankMap: gpioBankMap) {
                return FDTSpeakerAmpInfo(hasExternalAmplifier: true, spkControlGPIO: gpio, source: "spk-ctl-gpios")
            }
            if let prop = node.properties["use-ext-amplifier"] {
                let enabled = prop.isEmpty || (prop.count >= 4 && prop.u32BE(0) != 0)
                if enabled {
                    return FDTSpeakerAmpInfo(hasExternalAmplifier: true, spkControlGPIO: nil, source: "use-ext-amplifier")
                }
            }
        }

        // 2. Enabled sound card referencing an amplifier via simple-audio-card,aux-devs
        var disabledAuxTargets = Set<Int>()
        for node in nodes {
            let auxPhandles = node.u32ArrayBE("simple-audio-card,aux-devs")
            guard !auxPhandles.isEmpty else { continue }
            for ph in auxPhandles {
                guard let targetIdx = phandleMap[ph] else { continue }
                let target = nodes[targetIdx]
                let looksLikeAmp = target.name.lowercased().contains("amplifier")
                    || target.stringList("compatible").contains { $0.lowercased().contains("amplifier") }
                guard looksLikeAmp else { continue }
                if !node.isDisabled && !target.isDisabled {
                    let gpio = parseGPIO(target.properties["enable-gpios"] ?? target.properties["enable-gpio"],
                                         gpioBankMap: gpioBankMap)
                    return FDTSpeakerAmpInfo(hasExternalAmplifier: true, spkControlGPIO: gpio, source: target.name)
                } else {
                    disabledAuxTargets.insert(targetIdx)
                }
            }
        }

        // 3. Standalone enabled audio-amplifier node not exclusively bound to a disabled sound card
        for (index, node) in nodes.enumerated() where !node.isDisabled && !disabledAuxTargets.contains(index) {
            let looksLikeAmp = node.name.lowercased() == "audio-amplifier"
                || node.stringList("compatible").contains { $0.lowercased() == "simple-audio-amplifier" }
            if looksLikeAmp {
                let gpio = parseGPIO(node.properties["enable-gpios"] ?? node.properties["enable-gpio"],
                                     gpioBankMap: gpioBankMap)
                return FDTSpeakerAmpInfo(hasExternalAmplifier: true, spkControlGPIO: gpio, source: node.name)
            }
        }

        return FDTSpeakerAmpInfo(hasExternalAmplifier: false, spkControlGPIO: nil, source: nil)
    }

    // MARK: - Low-Level Safe Readers

    private static func readU32BE(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24
            | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8
            | UInt32(bytes[offset + 3])
    }

    private static func readCString(_ bytes: [UInt8], from start: Int, limit: Int) throws -> String {
        let maxEnd = min(limit, start + maxNameLength)
        var end = start
        while end < maxEnd && bytes[end] != 0 {
            end += 1
        }
        guard end < limit, bytes[end] == 0 else {
            throw FDTError.malformed("unterminated FDT string")
        }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    private static func readCStringAligned(_ bytes: [UInt8], from start: Int, limit: Int) throws -> (String, Int) {
        let maxEnd = min(limit, start + maxNameLength)
        var end = start
        while end < maxEnd && bytes[end] != 0 {
            end += 1
        }
        guard end < limit, bytes[end] == 0 else {
            throw FDTError.malformed("unterminated FDT node name")
        }
        let name = String(decoding: bytes[start..<end], as: UTF8.self)
        let afterNul = end + 1
        let lengthWithNul = afterNul - start
        let pad = (4 - (lengthWithNul & 3)) & 3
        guard pad <= limit - afterNul else { throw FDTError.truncated }
        return (name, afterNul + pad)
    }

    private static func decodeHexBytes<S: StringProtocol>(_ hex: S) -> [UInt8]? {
        let chars = Array(hex.utf8)
        guard !chars.isEmpty, chars.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(chars.count / 2)
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 48...57: c - 48
            case 65...70: c - 55
            case 97...102: c - 87
            default: nil
            }
        }
        var i = 0
        while i < chars.count {
            guard let hi = nibble(chars[i]), let lo = nibble(chars[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
            i += 2
        }
        return out
    }
}
