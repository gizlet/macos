import Darwin
import DiskArbitration
import Foundation
import zlib

/// Errors raised while reading, exporting, or toggling boot logs on a TF card's FAT volume.
public enum BootLogsError: Error, Equatable, LocalizedError, Sendable {
    /// Refused a write/delete on a non-`GIZLETBOOT` or write-protected volume.
    case readOnlyVolume(String)
    /// The mounted device or card identity changed before the write began.
    case cardChanged(String)
    /// A candidate file or directory is a symlink or escapes the volume root.
    case unsafePath(String)
    /// A file exceeded the safety size limit.
    case fileTooLarge(String, Int)
    /// Underlying filesystem or archive error.
    case io(String)

    public var errorDescription: String? {
        switch self {
        case .readOnlyVolume(let name):
            "Volume “\(name)” is read-only; diagnostic options can only be written to a writable GIZLETBOOT"
        case .cardChanged(let name):
            "The card behind “\(name)” changed or was unmounted; nothing was written"
        case .unsafePath(let name):
            "Refused unsafe path or symlink “\(name)”"
        case .fileTooLarge(let name, let limit):
            "“\(name)” exceeds the \(limit) byte limit"
        case .io(let detail):
            detail
        }
    }
}

/// A mounted FAT/exFAT volume inspected for boot logs without privilege elevation.
public struct BootLogVolume: Equatable, Hashable, Sendable {
    public var name: String
    public var kind: String?
    public var mountPoint: URL
    /// Whether the underlying disk medium is writable (false for write-protected SD cards).
    public var isWritable: Bool
    /// Partition BSD name from Disk Arbitration (e.g. `"disk4s1"`), verified via `fstatfs` before any mutation.
    public var partitionBSDName: String?
    /// Whole-disk identity captured at inspection time, re-verified via Disk Arbitration after opening the root `dirfd`.
    public var diskIdentity: DiskIdentity?

    public init(name: String, kind: String? = nil, mountPoint: URL, isWritable: Bool = true,
                partitionBSDName: String? = nil, diskIdentity: DiskIdentity? = nil) {
        self.name = name
        self.kind = kind
        self.mountPoint = mountPoint
        self.isWritable = isWritable
        self.partitionBSDName = partitionBSDName
        self.diskIdentity = diskIdentity
    }

    public var isGizletBoot: Bool {
        name.caseInsensitiveCompare(CardBootLogs.gizletBootVolumeName) == .orderedSame
    }
}

/// Automatic 5-stage diagnostic classification of a TF card.
public enum BootLogStage: String, Equatable, Hashable, Sendable {
    case stage0NoBootLog = "STAGE_0_NO_BOOT_LOG"
    case stage1UBootHalt = "STAGE_1_UBOOT_HALT"
    case stage1UBootOnly = "STAGE_1_UBOOT_ONLY"
    case stage2LinuxBooted = "STAGE_2_LINUX_BOOTED"
    case stockCard = "STOCK_CARD"
}

/// Active frequency overrides and board selection present on `GIZLETBOOT`.
public struct DiagnosticOptions: Equatable, Sendable {
    /// Active override entries found on `GIZLETBOOT` (e.g. `freq.txt(cpu=816-1296,gpu=200-480)` or legacy flags).
    public var activeOverrides: [String]
    /// Human-readable summary parsed from `GIZLETBOOT/freq.txt` (e.g. `"cpu=816-1296, gpu=200-480"`), if present.
    public var freqSummary: String?
    /// Normalized value of `dtbs/selection.txt` (`"auto"`, `"<board>.dtb"`, or `"invalid:<token>"`),
    /// or `nil` on older OS cards that do not ship `dtbs/`.
    public var boardSelection: String?

    public var hasCustomFreq: Bool { !activeOverrides.isEmpty }

    public init(activeOverrides: [String] = [], freqSummary: String? = nil, boardSelection: String? = nil) {
        self.activeOverrides = activeOverrides
        self.freqSummary = freqSummary
        self.boardSelection = boardSelection
    }
}

/// Category of a log or hardware file found on a mounted card volume.
public enum BootLogFileKind: Equatable, Hashable, Sendable {
    case ubootLog
    case emmcDTB
    case emmcBootConfig
    case linuxBootLog
    case linuxLateLog
    case linuxShutdownLog
    case otherLog
    case diagnosticSnapshot
    case stockDTB
    case stockBootConfig
}

/// One relevant log, config, or DTB file discovered on a mounted volume.
public struct BootLogFile: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { "\(volume.name):\(relativePath)" }
    public var volume: BootLogVolume
    public var url: URL
    public var relativePath: String
    public var displayName: String
    public var size: UInt64
    public var modifiedAt: Date?
    public var kind: BootLogFileKind
    public var isOpenable: Bool

    public init(volume: BootLogVolume, url: URL, relativePath: String, displayName: String,
                size: UInt64, modifiedAt: Date? = nil, kind: BootLogFileKind, isOpenable: Bool) {
        self.volume = volume
        self.url = url
        self.relativePath = relativePath
        self.displayName = displayName
        self.size = size
        self.modifiedAt = modifiedAt
        self.kind = kind
        self.isOpenable = isOpenable
    }
}

/// Parsed representation of `uboot.log` (both legacy v1 `env export` and v2 structured format).
public struct UBootLogInfo: Equatable, Sendable {
    public var formatVersion: Int
    public var topLevel: [String: String]
    public var topLevelOrder: [String]
    public var sections: [String: [String]]
    public var sectionOrder: [String]

    public init(formatVersion: Int, topLevel: [String: String], topLevelOrder: [String],
                sections: [String: [String]], sectionOrder: [String]) {
        self.formatVersion = formatVersion
        self.topLevel = topLevel
        self.topLevelOrder = topLevelOrder
        self.sections = sections
        self.sectionOrder = sectionOrder
    }

    public var gizletStage: String? { topLevel["gizlet_stage"] }
    public var hwrev: String? { topLevel["hwrev"] }
    public var dtbName: String? { topLevel["dtb_name"] }
    public var gizletEMMC: String? { topLevel["gizlet_emmc"] }
    public var gizletLCDRst: String? { topLevel["gizlet_lcd_rst"] }
    public var gizletSelectMode: String? { topLevel["gizlet_select_mode"] }
    public var gizletSelectFile: String? { topLevel["gizlet_select_file"] }
    public var gizletSelection: String? { topLevel["gizlet_selection"] }
    public var gizletDTB: String? { topLevel["gizlet_dtb"] }
    public var gizletDiag: String? { topLevel["gizlet_diag"] }
    public var bootargs: String? { topLevel["bootargs"] }

    /// Extracts `vbat_mv` from the `[pmic]` section when present.
    public var vbatMillivolts: Int? {
        guard let pmicLines = sections["pmic"] else { return nil }
        for line in pmicLines {
            for token in line.split(whereSeparator: \.isWhitespace) where token.hasPrefix("vbat_mv=") {
                if let val = Int(token.dropFirst("vbat_mv=".count)) {
                    return val
                }
            }
        }
        return nil
    }
}

/// Parsed summary extracted from `gizlet.log`, `gizlet-late.log`, and `gizlet-shutdown.log`.
public struct LinuxBootLogInfo: Equatable, Sendable {
    public var diagSummaryLines: [String]
    public var osVersion: String?
    public var kernelVersion: String?
    public var machineModel: String?
    public var dsiProbe: String?
    public var drmStatus: [String]
    public var backlight: String?
    public var audioCards: [String]
    public var usbDevices: [String]
    public var wifiPower: [String]
    public var iwdErrors: [String]
    public var failedUnits: [String]
    public var dataMountsStatus: String?
    public var keyDmesgLines: [String]

    public init(diagSummaryLines: [String] = [], osVersion: String? = nil, kernelVersion: String? = nil,
                machineModel: String? = nil, dsiProbe: String? = nil, drmStatus: [String] = [],
                backlight: String? = nil, audioCards: [String] = [], usbDevices: [String] = [],
                wifiPower: [String] = [], iwdErrors: [String] = [],
                failedUnits: [String] = [], dataMountsStatus: String? = nil, keyDmesgLines: [String] = []) {
        self.diagSummaryLines = diagSummaryLines
        self.osVersion = osVersion
        self.kernelVersion = kernelVersion
        self.machineModel = machineModel
        self.dsiProbe = dsiProbe
        self.drmStatus = drmStatus
        self.backlight = backlight
        self.audioCards = audioCards
        self.usbDevices = usbDevices
        self.wifiPower = wifiPower
        self.iwdErrors = iwdErrors
        self.failedUnits = failedUnits
        self.dataMountsStatus = dataMountsStatus
        self.keyDmesgLines = keyDmesgLines
    }
}

/// Complete read-only inspection result for a TF card's boot logs.
public struct BootLogReport: Equatable, Sendable {
    public var isGizletCard: Bool
    public var stage: BootLogStage
    public var primaryVolume: BootLogVolume?
    public var volumes: [BootLogVolume]
    public var files: [BootLogFile]
    public var uboot: UBootLogInfo?
    public var linux: LinuxBootLogInfo?
    public var inspectedDTBs: [FDTInspection]
    public var stockBootConfig: String?
    public var diagnosticOptions: DiagnosticOptions
    public var summary: String

    public init(isGizletCard: Bool, stage: BootLogStage, primaryVolume: BootLogVolume?,
                volumes: [BootLogVolume], files: [BootLogFile], uboot: UBootLogInfo?,
                linux: LinuxBootLogInfo?, inspectedDTBs: [FDTInspection],
                stockBootConfig: String?, diagnosticOptions: DiagnosticOptions, summary: String) {
        self.isGizletCard = isGizletCard
        self.stage = stage
        self.primaryVolume = primaryVolume
        self.volumes = volumes
        self.files = files
        self.uboot = uboot
        self.linux = linux
        self.inspectedDTBs = inspectedDTBs
        self.stockBootConfig = stockBootConfig
        self.diagnosticOptions = diagnosticOptions
        self.summary = summary
    }
}

/// Privacy redactor applied to clipboard summaries and exported text logs.
public enum BootLogRedactor {
    // Process listings (`ps`) join argv with spaces and drop shell quotes, so any
    // credential/connect span is redacted conservatively through the end of the line.
    private static let passphraseRegex = try! NSRegularExpression(
        pattern: #"(?i)(--passphrase)(?:=|\s+)[^\r\n]*"#
    )
    private static let sshPasswordRegex = try! NSRegularExpression(
        pattern: #"(?i)(ssh-password)(?:=|\s+)[^\r\n]*"#
    )
    private static let passwordArgRegex = try! NSRegularExpression(
        pattern: #"(?i)(?<!\S)(--password)(?:=|\s+)[^\r\n]*"#
    )
    private static let wpaPassphraseCmdRegex = try! NSRegularExpression(
        pattern: #"(?i)(\bwpa_passphrase\s+)[^\r\n]*"#
    )
    private static let iwctlConnectRegex = try! NSRegularExpression(
        pattern: #"(?i)(\biwctl\b[^\r\n]*?\bconnect(?:-\S+)?\s+)[^\r\n]*"#
    )
    private static let stationConnectRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(station\s+)\S+(\s+connect(?:-\S+)?\s+)[^\r\n]*"#
    )
    private static let jsonSecretKVRegex = try! NSRegularExpression(
        pattern: #"(?i)("[A-Za-z0-9_.-]*(?:psk|wpa_passphrase|passphrase|password|passwd|wifi_pass|secret|token)"\s*:\s*")(?:\\.|[^"\\\r\n])*""#
    )
    private static let jsonSsidKVRegex = try! NSRegularExpression(
        pattern: #"(?i)("(?:e?ssid|network_name)"\s*:\s*")(?:\\.|[^"\\\r\n])*""#
    )
    private static let secretKVRegex = try! NSRegularExpression(
        pattern: #"(?i)\b([A-Za-z0-9_.-]*(?:psk|wpa_passphrase|passphrase|password|passwd|wifi_pass|secret|token))(\s*=\s*)[^\r\n]*"#
    )
    private static let ssidKVRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(e?ssid|network_name)(\s*[:=]\s*)[^\r\n]*"#
    )
    private static let connectedNetworkRegex = try! NSRegularExpression(
        pattern: #"(?i)(Connected network(?>[ \t]*:[ \t]*|[ \t]+))[^\r\n]+"#
    )
    private static let macUserPathRegex = try! NSRegularExpression(
        pattern: #"/Users/(?!\[REDACTED\](?=[/\s"'`,;:\)\]]|$))[^/\s"'`,;:\)\]]+"#
    )
    private static let winUserPathRegex = try! NSRegularExpression(
        pattern: #"(?i)\b[A-Z]:\\Users\\(?!\[REDACTED\](?=[\\\s"'`,;:\)\]]|$))[^\\\s"'`,;:\)\]]+"#
    )
    private static let macAddressRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Fa-f:])(?:(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}|(?:[0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2})(?![0-9A-Fa-f:])"#
    )
    private static let ipv4Regex = try! NSRegularExpression(
        pattern: #"(?<![0-9.])(?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})(?:\.(?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})){3}(?:/(?:3[0-2]|[12]?[0-9]))?(?![0-9.])"#
    )
    // Candidate tokens with at least two colons that might be IPv6 (verified via inet_pton).
    private static let ipv6CandidateRegex = try! NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z:_])[0-9A-Fa-f:]*:[0-9A-Fa-f:]*:[0-9A-Fa-f:.]*(?:%[A-Za-z0-9._-]+)?(?:/\d{1,3})?(?![0-9A-Za-z:_])"#
    )

    /// Redacts credentials, SSIDs, local user paths, MAC addresses, public IPv4, and IPv6 addresses
    /// while preserving private/local IPv4 ranges for LAN and Mesh debugging.
    public static func redact(_ text: String) -> String {
        var result = text
        result = replace(result, regex: passphraseRegex, template: "$1 [REDACTED]")
        result = replace(result, regex: sshPasswordRegex, template: "$1 [REDACTED]")
        result = replace(result, regex: passwordArgRegex, template: "$1 [REDACTED]")
        result = replace(result, regex: wpaPassphraseCmdRegex, template: "$1[REDACTED]")
        result = replace(result, regex: stationConnectRegex, template: "$1[REDACTED]$2[REDACTED]")
        result = replace(result, regex: iwctlConnectRegex, template: "$1[REDACTED]")
        result = replace(result, regex: jsonSecretKVRegex, template: #"$1[REDACTED]""#)
        result = replace(result, regex: jsonSsidKVRegex, template: #"$1[REDACTED]""#)
        result = replace(result, regex: secretKVRegex, template: "$1$2[REDACTED]")
        result = replace(result, regex: ssidKVRegex, template: "$1$2[REDACTED]")
        result = replace(result, regex: connectedNetworkRegex, template: "$1[REDACTED]")
        result = replace(result, regex: macUserPathRegex, template: "/Users/[REDACTED]")
        result = replace(result, regex: winUserPathRegex, template: #"C:\\Users\\[REDACTED]"#)
        result = replace(result, regex: macAddressRegex, template: "[REDACTED_MAC]")
        result = redactPublicIPv4(result)
        result = redactIPv6(result)
        return result
    }

    private static func replace(_ input: String, regex: NSRegularExpression, template: String) -> String {
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        return regex.stringByReplacingMatches(in: input, options: [], range: range, withTemplate: template)
    }

    private static func redactPublicIPv4(_ input: String) -> String {
        let ns = input as NSString
        let matches = ipv4Regex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let token = ns.substring(with: match.range)
            if !isPrivateOrLocalIPv4(token) {
                mutable.replaceCharacters(in: match.range, with: "[REDACTED_IP]")
            }
        }
        return mutable as String
    }

    private static func isPrivateOrLocalIPv4(_ token: String) -> Bool {
        let addrPart = token.split(separator: "/", maxSplits: 1).first ?? Substring(token)
        let parts = addrPart.split(separator: ".")
        guard parts.count == 4,
              let a = UInt8(parts[0]),
              let b = UInt8(parts[1]),
              let c = UInt8(parts[2]),
              let d = UInt8(parts[3]) else {
            return false
        }
        return (a == 0 && b == 0 && c == 0 && d == 0)
            || a == 10
            || (a == 100 && (64...127).contains(b))
            || a == 127
            || (a == 169 && b == 254)
            || (a == 172 && (16...31).contains(b))
            || (a == 192 && b == 168)
    }

    private static func redactIPv6(_ input: String) -> String {
        let ns = input as NSString
        let matches = ipv6CandidateRegex.matches(in: input, options: [], range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return input }

        let mutable = NSMutableString(string: input)
        for match in matches.reversed() {
            let token = ns.substring(with: match.range)
            if isValidIPv6Token(token) {
                mutable.replaceCharacters(in: match.range, with: "[REDACTED_IPV6]")
            }
        }
        return mutable as String
    }

    private static func isValidIPv6Token(_ token: String) -> Bool {
        var base = token
        var hasPrefixLen = false
        if let slash = base.firstIndex(of: "/") {
            let prefixText = base[base.index(after: slash)...]
            guard let prefix = Int(prefixText), (0...128).contains(prefix) else { return false }
            base = String(base[..<slash])
            hasPrefixLen = true
        }
        if let pct = base.firstIndex(of: "%") {
            base = String(base[..<pct])
        }
        guard base.count >= 2, base.contains(":") else { return false }
        // Avoid false positives on bare `::` separators unless given a CIDR prefix like `::/0`.
        if base == "::" && !hasPrefixLen { return false }
        var addr = in6_addr()
        return base.withCString { inet_pton(AF_INET6, $0, &addr) == 1 }
    }
}

/// Zero-elevation boot log reader, summary formatter, ZIP exporter, and diagnostic flag manager.
///
/// Operates exclusively on mounted FAT/exFAT volumes (never raw disks, never `authopen`,
/// never `gizlet-card`, never partition 3 `/data`). Diagnostic writes are strictly limited
/// to `GIZLETBOOT` volumes and refuse any symlink or path traversal outside the volume root.
public enum CardBootLogs {
    public static let gizletBootVolumeName = "GIZLETBOOT"
    public static let freqConfigFileName = "freq.txt"
    /// Current and legacy frequency/diagnostic boot override files cleared when restoring defaults.
    public static let resettableFreqFileNames: [String] = [
        "freq.txt",
        "diag-safe",
        "overclock-cpu",
        "overclock-gpu",
        "cpu-freq-dynamic",
        "cpu-freq-overclock",
        "gpu-freq-dynamic",
        "gpu-freq-overclock",
    ]
    public static let dtbsDirName = "dtbs"
    public static let selectionFileName = "selection.txt"
    public static let boardsManifestFileName = "boards.json"
    public static let summaryHeader = "--- GIZLET BOOT LOG v2 ---"
    public static let summaryFooter = "--- END GIZLET BOOT LOG ---"
    public static let maxSummaryLength = 4_000
    public static let maxFileBytes = 2 << 20
    public static let maxBundleTotalBytes = 10 << 20
    public static let maxDiagnosticsFiles = 32
    public static let diagnosticsDirName = "diagnostics"
    public static let maxDmesgKeyLines = 20

    private static let maxLogParseBytes = 4 << 20
    private static let maxRootExtraLogs = 64
    private static let maxSummaryFilesListLength = 320
    private static let haltStages: Set<String> = ["low-battery", "load-failed", "booti-returned"]
    private static let fatVolumeKinds: Set<String> = ["msdos", "exfat", "fat", "vfat", "fat16", "fat32"]
    private static let maxStockDTBs = 8

    private static let excludedExactNames: Set<String> = [
        "setup.ini",
        "authorized_keys",
        "image",
        "boot.scr",
        "features",
        "freq.txt",
        "diag-safe",
        "overclock-cpu",
        "overclock-gpu",
        "cpu-freq-dynamic",
        "cpu-freq-overclock",
        "gpu-freq-dynamic",
        "gpu-freq-overclock",
    ]
    private static let excludedExtensions: Set<String> = [".key", ".pem", ".p12", ".pfx"]
    private static let rootExtraLogExtensions: Set<String> = [".log", ".txt"]
    private static let diagnosticSnapshotExtensions: Set<String> = [".log", ".txt", ".json", ".ini", ".csv"]

    /// Returns `true` when `fileName` (basename) must never be listed, exported, previewed, or deleted.
    public static func isExcludedFileName(_ fileName: String) -> Bool {
        guard !fileName.isEmpty,
              fileName != ".",
              fileName != "..",
              !fileName.contains("/"),
              !fileName.contains("\\"),
              !fileName.contains("\0") else {
            return true
        }
        if fileName.hasPrefix(".") { return true }
        let lower = fileName.lowercased()
        if excludedExactNames.contains(lower) { return true }
        if lower.hasPrefix("force-") { return true }
        if excludedExtensions.contains(where: { lower.hasSuffix($0) }) { return true }
        return false
    }

    /// Returns `true` when a root filename on `GIZLETBOOT` is an `emmc-*.dtb` dump.
    static func isEmmcDTBFileName(_ fileName: String) -> Bool {
        guard !isExcludedFileName(fileName) else { return false }
        let lower = fileName.lowercased()
        return lower.hasPrefix("emmc-") && lower.hasSuffix(".dtb") && lower.count > "emmc-.dtb".count
    }

    /// Returns `true` when a root filename on `GIZLETBOOT` is eligible for `clearOldLogs`.
    static func isClearableRootFileName(_ fileName: String) -> Bool {
        guard !isExcludedFileName(fileName) else { return false }
        let lower = fileName.lowercased()
        return lower.hasSuffix(".log")
            || lower == "emmc-boot.txt"
            || isEmmcDTBFileName(fileName)
    }

    private static func isAllowedRootExtraLogName(_ fileName: String) -> Bool {
        guard !isExcludedFileName(fileName) else { return false }
        let lower = fileName.lowercased()
        return rootExtraLogExtensions.contains(where: { lower.hasSuffix($0) })
    }

    private static func isAllowedDiagnosticSnapshotName(_ fileName: String) -> Bool {
        guard !isExcludedFileName(fileName) else { return false }
        let lower = fileName.lowercased()
        return diagnosticSnapshotExtensions.contains(where: { lower.hasSuffix($0) })
    }

    /// Formats the `[client]` identification string for the current Mac.
    public static func defaultClientInfo(appVersion: String) -> String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let osVer = v.patchVersion > 0
            ? "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
            : "\(v.majorVersion).\(v.minorVersion)"
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        return "Gizlet macOS \(appVersion) (macOS \(osVer) \(arch))"
    }

    /// Why a disk may not be inspected for boot logs; nil when read-only inspection is allowed.
    ///
    /// Keeps every safety boundary of `diskProblem` (never system/protected disks, APFS
    /// containers, internal non-removable disks, or disk images unless allowed), while
    /// permitting write-protected and smaller removable cards for read-only diagnostics.
    public static func inspectProblem(_ disk: DiskInfo, protected: Set<String>, allowDiskImages: Bool = false) -> String? {
        guard disk.bsdName.range(of: #"^disk[0-9]+$"#, options: .regularExpression) != nil else { return "not a whole disk" }
        if protected.contains(disk.bsdName) { return "the system disk or the disk Gizlet runs from" }
        if disk.isSynthesized { return "an APFS container" }
        if disk.isVirtual && !allowDiskImages { return "a disk image" }
        if disk.isInternal && !disk.isRemovable { return "an internal disk" }
        if !disk.isRemovable && !disk.isEjectable { return "not removable" }
        return nil
    }

    /// Returns mounted FAT/exFAT volumes belonging to `disk`.
    public static func volumes(of disk: DiskInfo) -> [BootLogVolume] {
        disk.volumes.compactMap { vol in
            guard let mountPoint = vol.mountPoint else { return nil }
            let name = (vol.name?.isEmpty == false ? vol.name! : mountPoint.lastPathComponent)
            let isGizlet = name.caseInsensitiveCompare(gizletBootVolumeName) == .orderedSame
            let kindAllowed: Bool
            if let kind = vol.kind?.lowercased(), !kind.isEmpty {
                kindAllowed = isGizlet || fatVolumeKinds.contains(kind)
            } else {
                kindAllowed = true
            }
            guard kindAllowed else { return nil }
            return BootLogVolume(name: name, kind: vol.kind, mountPoint: mountPoint,
                                 isWritable: disk.isWritable, partitionBSDName: vol.bsdName,
                                 diskIdentity: disk.identity)
        }
    }

    /// Inspects mounted FAT/exFAT volumes of `disk` without any privilege elevation.
    public static func inspect(disk: DiskInfo, appVersion: String = "0.0.0") -> BootLogReport {
        let mounted = volumes(of: disk)
        let clientInfo = defaultClientInfo(appVersion: appVersion)
        let hasUnmountedGizlet = !mounted.contains(where: \.isGizletBoot)
            && disk.volumes.contains(where: { $0.name?.caseInsensitiveCompare(gizletBootVolumeName) == .orderedSame })
        if hasUnmountedGizlet {
            let summary = buildGizletSummary(
                clientInfo: clientInfo,
                stage: .stage0NoBootLog,
                files: [],
                options: DiagnosticOptions(),
                uboot: nil,
                linux: nil,
                emmcDTBs: []
            )
            return BootLogReport(
                isGizletCard: true,
                stage: .stage0NoBootLog,
                primaryVolume: nil,
                volumes: mounted,
                files: [],
                uboot: nil,
                linux: nil,
                inspectedDTBs: [],
                stockBootConfig: nil,
                diagnosticOptions: DiagnosticOptions(),
                summary: summary
            )
        }
        return inspect(volumes: mounted, clientInfo: clientInfo)
    }

    /// Inspects an explicit list of mounted volumes (used directly by unit tests).
    public static func inspect(volumes: [BootLogVolume], clientInfo: String = "Gizlet macOS") -> BootLogReport {
        if let gizletVol = volumes.first(where: \.isGizletBoot) {
            return inspectGizletCard(volume: gizletVol, allVolumes: volumes, clientInfo: clientInfo)
        }
        return inspectStockCard(volumes: volumes, clientInfo: clientInfo)
    }

    // MARK: - Gizlet Card Inspection

    private static func inspectGizletCard(volume: BootLogVolume, allVolumes: [BootLogVolume], clientInfo: String) -> BootLogReport {
        let fs = SafeVolumeFS(volume: volume)
        var files: [BootLogFile] = []
        var claimedRootLower = Set<String>()

        func findFile(_ name: String, kind: BootLogFileKind, openable: Bool) -> BootLogFile? {
            guard let meta = fs.locateRegularFile(relativePath: name) else { return nil }
            claimedRootLower.insert(meta.relativePath.lowercased())
            return BootLogFile(volume: volume, url: meta.url, relativePath: meta.relativePath,
                               displayName: meta.relativePath, size: meta.size,
                               modifiedAt: meta.modifiedAt, kind: kind, isOpenable: openable)
        }

        // P0: Core boot logs and eMMC boot config
        let ubootFile = findFile("uboot.log", kind: .ubootLog, openable: true)
        if let ubootFile { files.append(ubootFile) }

        let gizletLogFile = findFile("gizlet.log", kind: .linuxBootLog, openable: true)
        if let gizletLogFile { files.append(gizletLogFile) }

        let gizletLateFile = findFile("gizlet-late.log", kind: .linuxLateLog, openable: true)
        if let gizletLateFile { files.append(gizletLateFile) }

        let gizletShutdownFile = findFile("gizlet-shutdown.log", kind: .linuxShutdownLog, openable: true)
        if let gizletShutdownFile { files.append(gizletShutdownFile) }

        if let emmcBoot = findFile("emmc-boot.txt", kind: .emmcBootConfig, openable: true) {
            files.append(emmcBoot)
        }

        // Enumerate remaining root regular files once (non-symlink, strictly inside volume)
        let rootEntries = fs.listRootRegularFiles()

        // P1: emmc-*.dtb files (sorted naturally)
        let emmcDTBMetas = rootEntries
            .filter { !claimedRootLower.contains($0.relativePath.lowercased()) && isEmmcDTBFileName($0.relativePath) }
            .sorted { $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending }
        var emmcDTBFiles: [BootLogFile] = []
        for meta in emmcDTBMetas {
            claimedRootLower.insert(meta.relativePath.lowercased())
            let dtbFile = BootLogFile(volume: volume, url: meta.url, relativePath: meta.relativePath,
                                      displayName: meta.relativePath, size: meta.size,
                                      modifiedAt: meta.modifiedAt, kind: .emmcDTB, isOpenable: false)
            files.append(dtbFile)
            emmcDTBFiles.append(dtbFile)
        }

        // P2: Additional root *.log / *.txt files (newest first, explicit exclusions applied)
        let extraRootMetas = rootEntries
            .filter { !claimedRootLower.contains($0.relativePath.lowercased()) && isAllowedRootExtraLogName($0.relativePath) }
            .sorted(by: newestFirstMetaOrder)
            .prefix(maxRootExtraLogs)
        for meta in extraRootMetas {
            files.append(BootLogFile(volume: volume, url: meta.url, relativePath: meta.relativePath,
                                     displayName: meta.relativePath, size: meta.size,
                                     modifiedAt: meta.modifiedAt, kind: .otherLog, isOpenable: true))
        }

        // P3: diagnostics/ depth-1 text snapshots (newest first, up to 32 files, no recursion, no symlinks)
        let diagMetas = fs.listRegularFiles(inSubdirectory: diagnosticsDirName, suffix: nil)
            .filter { meta in
                let baseName = (meta.relativePath as NSString).lastPathComponent
                return isAllowedDiagnosticSnapshotName(baseName)
            }
            .sorted(by: newestFirstMetaOrder)
            .prefix(maxDiagnosticsFiles)
        for meta in diagMetas {
            files.append(BootLogFile(volume: volume, url: meta.url, relativePath: meta.relativePath,
                                     displayName: meta.relativePath, size: meta.size,
                                     modifiedAt: meta.modifiedAt, kind: .diagnosticSnapshot, isOpenable: true))
        }

        // Parse uboot.log
        let ubootInfo: UBootLogInfo? = ubootFile.flatMap { file in
            guard let data = try? fs.readRegularFile(relativePath: file.relativePath, limit: maxFileBytes, truncate: true) else { return nil }
            return parseUBootLog(data)
        }

        // Parse gizlet.log, gizlet-late.log & gizlet-shutdown.log
        let gizletLogText: String? = gizletLogFile.flatMap { file in
            guard let data = try? fs.readRegularFile(relativePath: file.relativePath, limit: maxLogParseBytes, truncate: true) else { return nil }
            return decodeText(data)
        }
        let gizletLateText: String? = gizletLateFile.flatMap { file in
            guard let data = try? fs.readRegularFile(relativePath: file.relativePath, limit: maxLogParseBytes, truncate: true) else { return nil }
            return decodeText(data)
        }
        let gizletShutdownText: String? = gizletShutdownFile.flatMap { file in
            guard let data = try? fs.readRegularFile(relativePath: file.relativePath, limit: maxLogParseBytes, truncate: true) else { return nil }
            return decodeText(data)
        }
        let linuxInfo: LinuxBootLogInfo? = (gizletLogText != nil || gizletLateText != nil || gizletShutdownText != nil)
            ? parseLinuxLogs(bootLog: gizletLogText, lateLog: gizletLateText, shutdownLog: gizletShutdownText)
            : nil

        // Inspect emmc-*.dtb via FDTInspector
        var inspectedDTBs: [FDTInspection] = []
        for dtbFile in emmcDTBFiles {
            if let data = try? fs.readRegularFile(relativePath: dtbFile.relativePath, limit: FDTInspector.maxDTBSize),
               let inspected = try? FDTInspector.inspect(data: data, fileName: dtbFile.displayName) {
                inspectedDTBs.append(inspected)
            }
        }

        let options = readDiagnosticOptions(volume: volume)
        let stage = classifyGizletStage(hasUBootLog: ubootFile != nil, uboot: ubootInfo, hasGizletLog: gizletLogFile != nil)

        let summary = buildGizletSummary(
            clientInfo: clientInfo,
            stage: stage,
            files: files,
            options: options,
            uboot: ubootInfo,
            linux: linuxInfo,
            emmcDTBs: inspectedDTBs
        )

        return BootLogReport(
            isGizletCard: true,
            stage: stage,
            primaryVolume: volume,
            volumes: allVolumes,
            files: files,
            uboot: ubootInfo,
            linux: linuxInfo,
            inspectedDTBs: inspectedDTBs,
            stockBootConfig: nil,
            diagnosticOptions: options,
            summary: summary
        )
    }

    private static func newestFirstMetaOrder(_ lhs: SafeVolumeFS.FileMeta, _ rhs: SafeVolumeFS.FileMeta) -> Bool {
        let lTime = lhs.modifiedAt?.timeIntervalSince1970 ?? -Double.infinity
        let rTime = rhs.modifiedAt?.timeIntervalSince1970 ?? -Double.infinity
        if lTime != rTime { return lTime > rTime }
        return lhs.relativePath.localizedStandardCompare(rhs.relativePath) == .orderedAscending
    }

    private static func classifyGizletStage(hasUBootLog: Bool, uboot: UBootLogInfo?, hasGizletLog: Bool) -> BootLogStage {
        if hasGizletLog {
            return .stage2LinuxBooted
        }
        guard hasUBootLog else {
            return .stage0NoBootLog
        }
        if let stageValue = uboot?.gizletStage?.lowercased(), haltStages.contains(stageValue) {
            return .stage1UBootHalt
        }
        return .stage1UBootOnly
    }

    // MARK: - Stock Card Inspection (Strictly Read-Only)

    private static func inspectStockCard(volumes: [BootLogVolume], clientInfo: String) -> BootLogReport {
        var dtbFiles: [BootLogFile] = []
        var configFiles: [BootLogFile] = []
        var bootConfigSummary: String?
        var referencedDTBName: String?

        for volume in volumes {
            let fs = SafeVolumeFS(volume: volume)

            // Boot config files
            for candidate in ["boot.ini", "extlinux/extlinux.conf", "boot/extlinux/extlinux.conf"] {
                if let meta = fs.locateRegularFile(relativePath: candidate) {
                    let file = BootLogFile(volume: volume, url: meta.url, relativePath: meta.relativePath,
                                           displayName: meta.relativePath, size: meta.size,
                                           modifiedAt: meta.modifiedAt, kind: .stockBootConfig, isOpenable: true)
                    configFiles.append(file)
                    if bootConfigSummary == nil,
                       let data = try? fs.readRegularFile(relativePath: meta.relativePath, limit: 256 << 10, truncate: true) {
                        let parsed = parseStockBootConfig(text: decodeText(data), fileName: meta.relativePath)
                        if let parsed {
                            bootConfigSummary = parsed.summary
                            referencedDTBName = parsed.dtbName
                        }
                    }
                }
            }

            // Root *.dtb, dtb/*.dtb, and boot/*.dtb
            for dir in ["", "dtb", "boot"] {
                let entries = fs.listRegularFiles(inSubdirectory: dir, suffix: ".dtb")
                for meta in entries {
                    let file = BootLogFile(volume: volume, url: meta.url, relativePath: meta.relativePath,
                                           displayName: meta.relativePath, size: meta.size,
                                           modifiedAt: meta.modifiedAt, kind: .stockDTB, isOpenable: false)
                    dtbFiles.append(file)
                }
            }
        }

        // Prioritize referenced DTB first, then alphabetical by path
        let refLower = referencedDTBName?.lowercased()
        dtbFiles.sort { a, b in
            let aMatch = refLower != nil && (a.relativePath.lowercased() == refLower || (a.relativePath as NSString).lastPathComponent.lowercased() == refLower)
            let bMatch = refLower != nil && (b.relativePath.lowercased() == refLower || (b.relativePath as NSString).lastPathComponent.lowercased() == refLower)
            if aMatch != bMatch { return aMatch }
            return a.relativePath.localizedStandardCompare(b.relativePath) == .orderedAscending
        }
        if dtbFiles.count > maxStockDTBs {
            dtbFiles = Array(dtbFiles.prefix(maxStockDTBs))
        }

        var inspectedDTBs: [FDTInspection] = []
        for dtbFile in dtbFiles {
            let fs = SafeVolumeFS(volume: dtbFile.volume)
            if let data = try? fs.readRegularFile(relativePath: dtbFile.relativePath, limit: FDTInspector.maxDTBSize),
               let inspected = try? FDTInspector.inspect(data: data, fileName: dtbFile.displayName) {
                inspectedDTBs.append(inspected)
            }
        }

        let files = dtbFiles + configFiles
        let primaryVolume = files.first?.volume ?? volumes.first
        let summary = buildStockSummary(
            clientInfo: clientInfo,
            files: files,
            bootConfig: bootConfigSummary,
            dtbs: inspectedDTBs
        )

        return BootLogReport(
            isGizletCard: false,
            stage: .stockCard,
            primaryVolume: primaryVolume,
            volumes: volumes,
            files: files,
            uboot: nil,
            linux: nil,
            inspectedDTBs: inspectedDTBs,
            stockBootConfig: bootConfigSummary,
            diagnosticOptions: DiagnosticOptions(),
            summary: summary
        )
    }

    // MARK: - Diagnostic Flag & Board Selection Helpers (GIZLETBOOT Only)

    /// Parses `GIZLETBOOT/freq.txt` into a compact summary such as `"cpu=816-1296, gpu=200-480"`,
    /// or `nil` when no valid min/max pairs are present.
    public static func parseFreqSummary(_ text: String) -> String? {
        let trimmed = text.hasPrefix("\u{feff}") ? String(text.dropFirst()) : text
        var vals: [String: UInt32] = [:]
        for rawLine in trimmed.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let rawVal = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            let valid = !rawVal.isEmpty && rawVal.count <= 5 && rawVal.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.decimalDigits.contains($0) }
            if ["cpu_min", "cpu_max", "gpu_min", "gpu_max"].contains(key) {
                if valid, let n = UInt32(rawVal), n > 0 {
                    vals[key] = n
                } else {
                    vals.removeValue(forKey: key)
                }
            }
        }
        var parts: [String] = []
        if let cmin = vals["cpu_min"], let cmax = vals["cpu_max"], cmin <= cmax {
            parts.append("cpu=\(cmin)-\(cmax)")
        }
        if let gmin = vals["gpu_min"], let gmax = vals["gpu_max"], gmin <= gmax {
            parts.append("gpu=\(gmin)-\(gmax)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Reads active frequency overrides (`freq.txt` and legacy flags) and `dtbs/selection.txt` from a volume.
    public static func readDiagnosticOptions(volume: BootLogVolume) -> DiagnosticOptions {
        guard volume.isGizletBoot else { return DiagnosticOptions() }
        let fs = SafeVolumeFS(volume: volume)
        var overrides: [String] = []
        var freqSummary: String? = nil
        if fs.locateRegularFile(relativePath: freqConfigFileName) != nil {
            if let data = try? fs.readRegularFile(relativePath: freqConfigFileName, limit: 4096, truncate: true) {
                freqSummary = parseFreqSummary(decodeText(data))
            }
            if let summary = freqSummary {
                overrides.append("\(freqConfigFileName)(\(summary.replacingOccurrences(of: ", ", with: ",")))")
            } else {
                overrides.append(freqConfigFileName)
            }
        }
        for legacy in resettableFreqFileNames where legacy != freqConfigFileName {
            if fs.locateRegularFile(relativePath: legacy) != nil {
                overrides.append(legacy)
            }
        }
        let boardSelection: String? = readBoardConfig(volume: volume).map { config in
            if let invalid = config.invalidToken {
                return "invalid:\(invalid)"
            }
            return config.selection.rawValue
        }
        return DiagnosticOptions(activeOverrides: overrides, freqSummary: freqSummary, boardSelection: boardSelection)
    }

    /// Reads the `GIZLETBOOT/dtbs/` board catalog, available `.dtb` files, and `selection.txt`
    /// from a mounted volume without privilege elevation. Returns `nil` for older OS cards
    /// that do not have a `dtbs/` directory.
    public static func readBoardConfig(volume: BootLogVolume) -> CardBoardConfig? {
        guard volume.isGizletBoot else { return nil }
        let fs = SafeVolumeFS(volume: volume)
        guard fs.hasSubdirectory(named: dtbsDirName) else { return nil }

        let dtbFiles = fs.listRegularFiles(inSubdirectory: dtbsDirName, suffix: ".dtb")
            .map { ($0.relativePath as NSString).lastPathComponent.lowercased() }
            .filter { BoardSelection.isValidDTBFileName($0) }
        let availableDTBs = Array(Set(dtbFiles)).sorted()

        let catalog: BoardCatalog? = {
            guard let data = try? fs.readRegularFile(relativePath: "\(dtbsDirName)/\(boardsManifestFileName)", limit: 256 << 10) else {
                return nil
            }
            return try? JSONDecoder().decode(BoardCatalog.self, from: data)
        }()

        let selectionPath = "\(dtbsDirName)/\(selectionFileName)"
        let hasSelectionFile = fs.locateRegularFile(relativePath: selectionPath) != nil
        let defaultSelection = catalog?.defaultSelection ?? .auto
        var selection: BoardSelection = defaultSelection
        var invalidToken: String? = nil
        if hasSelectionFile,
           let data = try? fs.readRegularFile(relativePath: selectionPath, limit: 4096, truncate: true) {
            let text = String(decoding: data.prefix(512), as: UTF8.self)
            if let parsed = BoardSelection.parse(text) {
                selection = parsed
            } else {
                selection = defaultSelection
                invalidToken = BoardSelection.firstActiveToken(text) ?? "bad"
            }
        }

        let config = CardBoardConfig(
            selection: selection,
            invalidToken: invalidToken,
            catalog: catalog,
            availableDTBs: availableDTBs,
            hasSelectionFile: hasSelectionFile
        )
        return config.supportsSelection ? config : nil
    }

    /// Reads the `GIZLETBOOT/dtbs/` board config for a mounted `DiskInfo`, or `nil` if absent.
    public static func readBoardConfig(disk: DiskInfo) -> CardBoardConfig? {
        guard let gizletVol = volumes(of: disk).first(where: \.isGizletBoot) else { return nil }
        return readBoardConfig(volume: gizletVol)
    }

    /// Writes `GIZLETBOOT/dtbs/selection.txt` (`"auto\n"` or `"<file>.dtb\n"`) on a writable
    /// `GIZLETBOOT` volume without privilege elevation.
    public static func setBoardSelection(_ selection: BoardSelection, on volume: BootLogVolume) throws {
        try setBoardSelection(selection, on: volume, verifyIdentity: nil)
    }

    static func setBoardSelection(_ selection: BoardSelection, on volume: BootLogVolume, verifyIdentity: (() -> Bool)?) throws {
        guard volume.isGizletBoot, volume.isWritable else { throw BootLogsError.readOnlyVolume(volume.name) }
        if case .dtb(let name) = selection, !BoardSelection.isValidDTBFileName(name) {
            throw BootLogsError.unsafePath(name)
        }
        let payload = Data(selection.fileContent.utf8)
        let fs = SafeVolumeFS(volume: volume)
        try fs.withValidatedWritableRoot(verifyIdentity: verifyIdentity) { dirFD in
            try fs.writeRegularFileInSubdirectory(
                dirName: dtbsDirName,
                fileName: selectionFileName,
                data: payload,
                in: dirFD
            )
        }
    }

    /// Removes `freq.txt` and any legacy frequency / `diag-safe` override files from a writable
    /// `GIZLETBOOT` volume so the handheld boots in its default safest fixed-clock state.
    /// Returns the filenames that were removed.
    @discardableResult
    public static func resetFreqConfig(on volume: BootLogVolume) throws -> [String] {
        try resetFreqConfig(on: volume, verifyIdentity: nil)
    }

    @discardableResult
    static func resetFreqConfig(on volume: BootLogVolume, verifyIdentity: (() -> Bool)?) throws -> [String] {
        guard volume.isGizletBoot, volume.isWritable else { throw BootLogsError.readOnlyVolume(volume.name) }
        let fs = SafeVolumeFS(volume: volume)
        return try fs.withValidatedWritableRoot(verifyIdentity: verifyIdentity) { dirFD in
            let entries = try fs.listRootEntryNames(in: dirFD)
            var removed: [String] = []
            for target in resettableFreqFileNames {
                if let deleted = try fs.deleteRootFileIfPresent(named: target, in: dirFD, rootEntries: entries) {
                    removed.append(deleted)
                }
            }
            return removed
        }
    }

    /// Deletes old diagnostic log/dump files (root `*.log`, `emmc-*.dtb`, `emmc-boot.txt`, and
    /// regular files inside `diagnostics/`) from a writable `GIZLETBOOT` and returns the removed paths.
    ///
    /// Never follows symlinks or deletes excluded/system files (`setup.ini`, `authorized_keys`,
    /// `*.key`, `*.pem`, `features`, `freq.txt`, legacy boot flags, `Image`, `boot.scr`, or `dtbs/`).
    @discardableResult
    public static func clearOldLogs(on volume: BootLogVolume) throws -> [String] {
        try clearOldLogs(on: volume, verifyIdentity: nil)
    }

    @discardableResult
    static func clearOldLogs(on volume: BootLogVolume, verifyIdentity: (() -> Bool)?) throws -> [String] {
        guard volume.isGizletBoot, volume.isWritable else { throw BootLogsError.readOnlyVolume(volume.name) }
        let fs = SafeVolumeFS(volume: volume)
        return try fs.withValidatedWritableRoot(verifyIdentity: verifyIdentity) { dirFD in
            let entries = try fs.listRootEntryNames(in: dirFD)
            var removed: [String] = []
            for entry in entries.sorted() where isClearableRootFileName(entry) {
                if let deleted = try fs.deleteRegularFileIfPresent(named: entry, in: dirFD) {
                    removed.append(deleted)
                }
            }
            if let diagName = entries.first(where: { $0.caseInsensitiveCompare(diagnosticsDirName) == .orderedSame }) {
                let diagRemoved = try fs.clearRegularFilesInSubdirectory(named: diagName, in: dirFD) { childName in
                    !isExcludedFileName(childName)
                }
                removed.append(contentsOf: diagRemoved)
            }
            return removed
        }
    }

    // MARK: - .zip Bundle Export

    /// Exports `summary.txt` and all discovered logs/DTBs/snapshots (with every text file redacted
    /// and tail-truncated to 2 MiB) to a `.zip` file capped at `maxBundleTotalBytes` (10 MiB).
    ///
    /// Every source file is verified to be a regular non-symlink file inside its volume root.
    public static func exportZip(report: BootLogReport, to destination: URL) throws {
        var fileEntries: [(name: String, displayPath: String, data: Data)] = []
        var skippedPaths: [String] = []
        var seenLower = Set<String>(["summary.txt"])
        let multipleVolumes = Set(report.files.map(\.volume.name)).count > 1

        let initialSummaryBytes = Data((report.summary + "\n").utf8).count
        var usedFileBytes = 0
        var budgetExhausted = false

        for file in report.files {
            if budgetExhausted {
                skippedPaths.append(file.displayName)
                continue
            }

            let fs = SafeVolumeFS(volume: file.volume)
            let isTextFile: Bool
            switch file.kind {
            case .ubootLog, .linuxBootLog, .linuxLateLog, .linuxShutdownLog, .emmcBootConfig, .stockBootConfig, .otherLog, .diagnosticSnapshot:
                isTextFile = true
            case .emmcDTB, .stockDTB:
                isTextFile = false
            }

            let rawData: Data
            do {
                let readLimit = isTextFile ? (maxFileBytes + 65_536) : maxFileBytes
                rawData = try fs.readRegularFile(
                    relativePath: file.relativePath,
                    limit: readLimit,
                    truncate: isTextFile,
                    keepTail: isTextFile
                )
            } catch BootLogsError.fileTooLarge {
                // Skip oversized binary files (> 2 MiB) rather than aborting the whole export.
                continue
            }

            let payload: Data
            if isTextFile {
                let redacted = BootLogRedactor.redact(decodeText(rawData))
                payload = trimUTF8Tail(Data(redacted.utf8), limit: maxFileBytes)
            } else {
                payload = rawData
            }

            let basePath = sanitizeZipPath(file.relativePath)
            guard !basePath.isEmpty else { continue }
            var candidate = basePath
            if multipleVolumes && !report.isGizletCard {
                let prefix = sanitizeZipSegment(file.volume.name)
                if !prefix.isEmpty {
                    candidate = "\(prefix)/\(basePath)"
                }
            }

            if initialSummaryBytes + usedFileBytes + payload.count > maxBundleTotalBytes {
                budgetExhausted = true
                skippedPaths.append(file.displayName)
                continue
            }

            candidate = deduplicateZipName(candidate, seenLower: &seenLower)
            fileEntries.append((candidate, file.displayName, payload))
            usedFileBytes += payload.count
        }

        var summaryData = buildBundleSummaryData(baseSummary: report.summary, skippedPaths: skippedPaths)
        while summaryData.count + usedFileBytes > maxBundleTotalBytes, let dropped = fileEntries.popLast() {
            usedFileBytes -= dropped.data.count
            skippedPaths.insert(dropped.displayPath, at: 0)
            summaryData = buildBundleSummaryData(baseSummary: report.summary, skippedPaths: skippedPaths)
        }

        var entries: [(name: String, data: Data)] = [("summary.txt", summaryData)]
        entries.append(contentsOf: fileEntries.map { ($0.name, $0.data) })

        let archiveData = try SimpleZipWriter.build(entries: entries)
        do {
            try archiveData.write(to: destination, options: .atomic)
        } catch {
            throw BootLogsError.io("Could not write \(destination.lastPathComponent): \(error.localizedDescription)")
        }
    }

    private static func buildBundleSummaryData(baseSummary: String, skippedPaths: [String]) -> Data {
        guard !skippedPaths.isEmpty else {
            return Data((baseSummary + "\n").utf8)
        }
        let skippedLine = "bundle_skipped=" + BootLogRedactor.redact(skippedPaths.joined(separator: ","))
        let text: String
        if baseSummary.hasSuffix("\n\(summaryFooter)") {
            let body = baseSummary.dropLast(summaryFooter.count + 1)
            text = "\(body)\n\(skippedLine)\n\(summaryFooter)\n"
        } else {
            text = "\(baseSummary)\n\(skippedLine)\n"
        }
        return Data(text.utf8)
    }

    static func trimUTF8Tail(_ data: Data, limit: Int) -> Data {
        guard data.count > limit else { return data }
        var start = data.index(data.endIndex, offsetBy: -limit)
        // Advance past UTF-8 continuation bytes (10xxxxxx) so we never split a multi-byte character.
        while start < data.endIndex && (data[start] & 0xC0) == 0x80 {
            start = data.index(after: start)
        }
        return Data(data[start..<data.endIndex])
    }

    private static func sanitizeZipSegment(_ segment: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let cleaned = segment.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return str.isEmpty ? "volume" : str
    }

    private static func sanitizeZipPath(_ path: String) -> String {
        let parts = path.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        return parts.joined(separator: "/")
    }

    private static func deduplicateZipName(_ name: String, seenLower: inout Set<String>) -> String {
        let key = name.decomposedStringWithCanonicalMapping.lowercased()
        if seenLower.insert(key).inserted { return name }
        let ns = name as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var index = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem)-\(index)" : "\(stem)-\(index).\(ext)"
            if seenLower.insert(candidate.decomposedStringWithCanonicalMapping.lowercased()).inserted {
                return candidate
            }
            index += 1
        }
    }

    // MARK: - Parsers

    /// Parses both legacy `uboot.log` v1 (`env export`) and v2 (`# GIZLET UBOOT LOG v2`).
    public static func parseUBootLog(_ data: Data) -> UBootLogInfo {
        let text = decodeText(data)
        var formatVersion = 1
        var topLevel: [String: String] = [:]
        var topLevelOrder: [String] = []
        var sections: [String: [String]] = [:]
        var sectionOrder: [String] = []
        var currentSection: String?

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("#") {
                if line.uppercased().contains("GIZLET UBOOT LOG V2") {
                    formatVersion = 2
                }
                continue
            }
            if line.hasPrefix("[") && line.hasSuffix("]") && line.count > 2 {
                let name = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
                if !name.isEmpty {
                    currentSection = name
                    formatVersion = 2
                    if sections[name] == nil {
                        sections[name] = []
                        sectionOrder.append(name)
                    }
                    continue
                }
            }
            if let section = currentSection {
                sections[section, default: []].append(line)
            } else if let eq = line.firstIndex(of: "=") {
                let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
                let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                if !key.isEmpty {
                    if topLevel[key] == nil {
                        topLevelOrder.append(key)
                    }
                    topLevel[key] = val
                }
            }
        }

        return UBootLogInfo(
            formatVersion: formatVersion,
            topLevel: topLevel,
            topLevelOrder: topLevelOrder,
            sections: sections,
            sectionOrder: sectionOrder
        )
    }

    /// Parses `gizlet.log`, optional `gizlet-late.log`, and optional `gizlet-shutdown.log` into structured fields and key dmesg lines.
    public static func parseLinuxLogs(bootLog: String?, lateLog: String?, shutdownLog: String? = nil) -> LinuxBootLogInfo {
        var info = LinuxBootLogInfo()
        var bootDmesgLines: [String] = []
        var lateDmesgLines: [String] = []
        var shutdownDmesgLines: [String] = []

        if let bootLog {
            let sections = splitEqualsSections(bootLog)
            for (header, lines) in sections {
                let lower = header.lowercased()
                if lower.contains("diag summary") {
                    for line in lines {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        if trimmed.isEmpty { continue }
                        info.diagSummaryLines.append(trimmed)
                        if trimmed.hasPrefix("os_version=") {
                            info.osVersion = String(trimmed.dropFirst("os_version=".count))
                        } else if trimmed.hasPrefix("machine_model=") {
                            info.machineModel = String(trimmed.dropFirst("machine_model=".count))
                        } else if trimmed.hasPrefix("dsi_probe=") {
                            info.dsiProbe = String(trimmed.dropFirst("dsi_probe=".count))
                        }
                    }
                } else if lower.contains("boot log") {
                    if let uname = lines.first(where: { $0.hasPrefix("Linux ") }) {
                        info.kernelVersion = uname.trimmingCharacters(in: .whitespaces)
                    }
                } else if lower.contains("services") {
                    parseServiceSection(lines, into: &info)
                } else if lower.contains("display and input") {
                    parseDisplaySection(lines, into: &info)
                } else if lower == "dmesg" {
                    bootDmesgLines = lines
                }
            }
        }

        if let lateLog {
            let sections = splitEqualsSections(lateLog)
            for (header, lines) in sections {
                let lower = header.lowercased()
                if lower.contains("sound cards") {
                    for line in lines {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        if let parsed = parseSoundCardLine(trimmed) {
                            if !info.audioCards.contains(parsed) {
                                info.audioCards.append(parsed)
                            }
                        }
                    }
                } else if lower.contains("usb devices") {
                    for line in lines {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty, trimmed.contains(":") else { continue }
                        if let vidPid = extractUSBDeviceSummary(trimmed), !info.usbDevices.contains(vidPid) {
                            info.usbDevices.append(vidPid)
                        }
                    }
                } else if lower == "regulators" {
                    parseWifiPowerRegulators(lines, into: &info)
                } else if lower.contains("unit logs") {
                    parseIwdUnitErrors(lines, into: &info)
                } else if lower.contains("failed units") {
                    parseFailedUnits(lines, into: &info)
                } else if lower == "dmesg" {
                    lateDmesgLines = lines
                }
            }
        }

        if let shutdownLog {
            let sections = splitEqualsSections(shutdownLog)
            for (header, lines) in sections {
                let lower = header.lowercased()
                if lower.contains("unit logs") {
                    parseIwdUnitErrors(lines, into: &info)
                } else if lower.contains("failed units") {
                    parseFailedUnits(lines, into: &info)
                } else if lower == "dmesg" {
                    shutdownDmesgLines = lines
                }
            }
        }

        // Prefer gizlet-late.log dmesg (captures post-boot USB / Wi-Fi / firmware events), falling back to gizlet.log or gizlet-shutdown.log.
        let dmesgSourceLines = !lateDmesgLines.isEmpty
            ? lateDmesgLines
            : (!bootDmesgLines.isEmpty ? bootDmesgLines : shutdownDmesgLines)

        // Extract Machine model, panel DSI probe, and up to 20 high-signal dmesg lines.
        // Fall back to boot dmesg for early boot markers (Machine model / display ID) if late dmesg rolled past them.
        for source in [dmesgSourceLines, bootDmesgLines] {
            for line in source {
                if info.machineModel == nil, line.hasPrefix("["), let range = line.range(of: "] Machine model: ") {
                    let model = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    if !model.isEmpty { info.machineModel = model }
                }
                if info.dsiProbe == nil, line.contains("display ID ") || line.contains("panel-generic-dsi") {
                    if let idx = line.range(of: "display ID ") {
                        info.dsiProbe = String(line[idx.lowerBound...]).trimmingCharacters(in: .whitespaces)
                    }
                }
            }
            if info.machineModel != nil && info.dsiProbe != nil { break }
        }
        info.keyDmesgLines = selectKeyDmesgLines(dmesgSourceLines, maxLines: maxDmesgKeyLines)
        return info
    }

    private static func splitEqualsSections(_ text: String) -> [(header: String, lines: [String])] {
        var result: [(String, [String])] = []
        var currentHeader = ""
        var currentLines: [String] = []
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("== ") {
                if !currentHeader.isEmpty || !currentLines.isEmpty {
                    result.append((currentHeader, currentLines))
                }
                currentHeader = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                currentLines = []
            } else {
                currentLines.append(line)
            }
        }
        if !currentHeader.isEmpty || !currentLines.isEmpty {
            result.append((currentHeader, currentLines))
        }
        return result
    }

    private static func parseServiceSection(_ lines: [String], into info: inout LinuxBootLogInfo) {
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "data mounts ready" || trimmed == "data mounts unavailable" {
                info.dataMountsStatus = trimmed
            }
        }
        parseFailedUnits(lines, into: &info)
    }

    private static func parseFailedUnits(_ lines: [String], into info: inout LinuxBootLogInfo) {
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let parts = trimmed.split(whereSeparator: \.isWhitespace)
            if parts.count >= 3, parts[1] == "loaded", parts[2] == "failed" {
                let unit = String(parts[0])
                if !info.failedUnits.contains(unit) {
                    info.failedUnits.append(unit)
                }
            }
        }
    }

    private static func parseDisplaySection(_ lines: [String], into info: inout LinuxBootLogInfo) {
        var connectorStatus: [String: String] = [:]
        var connectorEnabled: [String: String] = [:]
        var connectorOrder: [String] = []
        var brightness: String?
        var blPower: String?

        for line in lines {
            guard let colon = line.range(of: ": ") else { continue }
            let path = String(line[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            let val = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("/sys/class/drm/") {
                let parts = path.split(separator: "/")
                // ["sys", "class", "drm", "card0-DSI-1", "status"]
                if parts.count >= 5 {
                    let conn = String(parts[3]).replacingOccurrences(of: "card0-", with: "")
                    let attr = String(parts[4])
                    if !connectorOrder.contains(conn) { connectorOrder.append(conn) }
                    if attr == "status" { connectorStatus[conn] = val }
                    if attr == "enabled" { connectorEnabled[conn] = val }
                }
            } else if path.hasPrefix("/sys/class/backlight/") {
                if path.hasSuffix("/brightness") { brightness = val }
                if path.hasSuffix("/bl_power") { blPower = val }
            }
        }

        for conn in connectorOrder {
            if let st = connectorStatus[conn] {
                if let en = connectorEnabled[conn] {
                    info.drmStatus.append("\(conn):\(st)(\(en))")
                } else {
                    info.drmStatus.append("\(conn):\(st)")
                }
            }
        }
        if let brightness {
            info.backlight = blPower.map { "\(brightness)(bl_power=\($0))" } ?? brightness
        }
    }

    private static func parseSoundCardLine(_ line: String) -> String? {
        // Format: " 0 [G80C           ]: simple-card - G80C"
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first, first.isNumber,
              let open = trimmed.firstIndex(of: "["),
              let close = trimmed.firstIndex(of: "]"),
              open < close else { return nil }
        let idx = trimmed[..<open].trimmingCharacters(in: .whitespaces)
        guard !idx.isEmpty, idx.allSatisfy(\.isNumber) else { return nil }
        let name = trimmed[trimmed.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        return "card\(idx):\(name)"
    }

    private static func extractUSBDeviceSummary(_ line: String) -> String? {
        // Format: "1-1: 0bda:8179 speed=480 Realtek 802.11n NIC"
        guard let colon = line.range(of: ": ") else { return nil }
        let rest = String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces)
        let tokens = rest.split(whereSeparator: \.isWhitespace)
        guard let vidPid = tokens.first, vidPid.count == 9, vidPid[vidPid.index(vidPid.startIndex, offsetBy: 4)] == ":" else {
            return nil
        }
        // Skip Linux root hubs (1d6b:0001 / 1d6b:0002 / 1d6b:0003)
        if vidPid.lowercased().hasPrefix("1d6b:") { return nil }
        let tail = tokens.dropFirst().filter { !$0.hasPrefix("speed=") }.prefix(3).joined(separator: " ")
        return tail.isEmpty ? String(vidPid) : "\(vidPid)(\(tail))"
    }

    private static func parseWifiPowerRegulators(_ lines: [String], into info: inout LinuxBootLogInfo) {
        // Format: "vcc_wifi: state=enabled uV=3300000 users=1"
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard let colon = trimmed.range(of: ":") else { continue }
            let name = String(trimmed[..<colon.lowerBound]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let lowerName = name.lowercased()
            let relevant = lowerName == "vcc_wifi"
                || lowerName == "otg_switch"
                || lowerName == "vcc_host"
                || lowerName.contains("wifi")
                || lowerName.contains("vbus")
                || lowerName.contains("otg_switch")
            guard relevant else { continue }

            let rest = trimmed[colon.upperBound...]
            var state: String?
            var microvolts: Int?
            for token in rest.split(whereSeparator: \.isWhitespace) {
                if token.hasPrefix("state=") {
                    let val = String(token.dropFirst("state=".count))
                    if !val.isEmpty { state = val }
                } else if token.hasPrefix("uV=") {
                    if let uv = Int(token.dropFirst("uV=".count)), uv > 0 {
                        microvolts = uv
                    }
                }
            }
            let st = state ?? "unknown"
            let formatted = microvolts.map { "\(name):\(st)(\($0 / 1000)mV)" } ?? "\(name):\(st)"
            if !info.wifiPower.contains(formatted) {
                info.wifiPower.append(formatted)
            }
        }
    }

    private static func parseIwdUnitErrors(_ lines: [String], into info: inout LinuxBootLogInfo) {
        let errorSignals = [
            "fail", "error", "unable", "could not", "cannot", "denied",
            "timeout", "no wireless", "exited", "rfkill", "crash",
            "segfault", "not found", "unsupported", "refused", "abort",
        ]
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            let mentionsIwd = lower.contains("iwd[") || lower.contains("iwd.service") || lower.contains("iwd:")
            guard mentionsIwd, errorSignals.contains(where: { lower.contains($0) }) else { continue }
            var concise = trimmed
            if concise.hasPrefix("["), let close = concise.firstIndex(of: "]") {
                concise = String(concise[concise.index(after: close)...]).trimmingCharacters(in: .whitespaces)
            }
            concise = String(concise.prefix(120))
            if !concise.isEmpty && !info.iwdErrors.contains(concise) {
                info.iwdErrors.append(concise)
                if info.iwdErrors.count >= 3 { break }
            }
        }
    }

    private static func selectKeyDmesgLines(_ lines: [String], maxLines: Int) -> [String] {
        let keywords = [
            "machine model:", "panel", "dsi", "drm", "backlight",
            "rk817", "rk809", "rk808", "pmic", "dwmmc", "mmc0", "mmc1", "mmcblk",
            "joypad", "saradc", "asoc", "simple-audio", "sound", "audio",
            "cpufreq", "opp", "oops", "panic", "bug:", "call trace",
            "usb ", "dwc2", "rtl8", "aic8800", "brcm", "cfg80211", "mac80211",
            "wlan", "rfkill", "firmware", "bluetooth", "iwd",
            "error", "failed", "timeout", "busy",
        ]
        var selected: [String] = []
        var lastMessage = ""
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let lower = trimmed.lowercased()
            guard keywords.contains(where: { lower.contains($0) }) else { continue }
            let body: String
            if trimmed.hasPrefix("["), let bracket = trimmed.firstIndex(of: "]") {
                body = String(trimmed[trimmed.index(after: bracket)...]).trimmingCharacters(in: .whitespaces)
            } else {
                body = trimmed
            }
            if body == lastMessage { continue }
            lastMessage = body
            selected.append(String(trimmed.prefix(180)))
            if selected.count >= maxLines { break }
        }
        return selected
    }

    private static func parseStockBootConfig(text: String, fileName: String) -> (summary: String, dtbName: String?)? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
            // extlinux: "FDT /rk3326-r36s-linux.dtb"
            if tokens.count >= 2, tokens[0].caseInsensitiveCompare("FDT") == .orderedSame {
                let dtb = tokens[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                let cleaned = dtb.hasPrefix("/") ? String(dtb.dropFirst()) : dtb
                return ("\(fileName) -> dtb=\(cleaned)", cleaned)
            }
            // boot.ini: "load mmc 1:1 ${dtb_loadaddr} rk3326-r36s-linux.dtb" or "setenv dtb_name ..."
            if let dtbToken = tokens.first(where: { $0.lowercased().hasSuffix(".dtb") || $0.lowercased().contains(".dtb\"") }) {
                let cleaned = dtbToken.trimmingCharacters(in: CharacterSet(charactersIn: "\"'/,;"))
                if !cleaned.isEmpty {
                    return ("\(fileName) -> dtb=\(cleaned)", cleaned)
                }
            }
        }
        return nil
    }

    private static func decodeText(_ data: Data) -> String {
        // U-Boot `env export` pads with NUL bytes; strip NULs cleanly.
        if data.contains(0) {
            return String(decoding: data.filter { $0 != 0 }, as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: - Summary Builder (<= 4000 characters)

    private static func formatSummaryFilesList(_ files: [BootLogFile]) -> String {
        guard !files.isEmpty else { return "none" }
        var shown: [String] = []
        var used = 0
        for (idx, file) in files.enumerated() {
            let name = file.displayName
            let added = shown.isEmpty ? name.count : (1 + name.count)
            if !shown.isEmpty && used + added > maxSummaryFilesListLength {
                let remaining = files.count - idx
                return shown.joined(separator: ",") + ",+\(remaining) more"
            }
            if shown.isEmpty && name.count > maxSummaryFilesListLength {
                let truncated = String(name.prefix(maxSummaryFilesListLength))
                let remaining = files.count - 1
                return remaining > 0 ? "\(truncated),+\(remaining) more" : truncated
            }
            shown.append(name)
            used += added
        }
        return shown.joined(separator: ",")
    }

    private static func buildGizletSummary(
        clientInfo: String,
        stage: BootLogStage,
        files: [BootLogFile],
        options: DiagnosticOptions,
        uboot: UBootLogInfo?,
        linux: LinuxBootLogInfo?,
        emmcDTBs: [FDTInspection]
    ) -> String {
        let overrides = options.activeOverrides.isEmpty ? "none" : options.activeOverrides.joined(separator: ",")
        let fileList = formatSummaryFilesList(files)

        var headerLines = [
            summaryHeader,
            "[client]",
            "app=\(clientInfo)",
            "[card]",
            "kind=gizlet-os",
            "stage=\(stage.rawValue)",
            "overrides=\(overrides)",
        ]
        if let boardSelection = options.boardSelection {
            headerLines.append("board_selection=\(boardSelection)")
        }
        headerLines.append("files=\(fileList)")

        var ubootLines = buildUBootSummaryLines(uboot: uboot, emmcDTBs: emmcDTBs)
        var linuxLines = buildLinuxSummaryLines(stage: stage, uboot: uboot, linux: linux)
        var dmesgLines = buildDmesgSummaryLines(stage: stage, uboot: uboot, linux: linux, hasEMMCDTB: !emmcDTBs.isEmpty)

        // Redact every section before length budgeting so final character count is exact
        headerLines = headerLines.map(BootLogRedactor.redact)
        ubootLines = ubootLines.map(BootLogRedactor.redact)
        linuxLines = linuxLines.map(BootLogRedactor.redact)
        dmesgLines = dmesgLines.map(BootLogRedactor.redact)

        return assembleWithBudget(
            fixedHead: headerLines,
            sections: [
                (title: "[uboot]", lines: ubootLines, trimPriority: 3),
                (title: "[linux]", lines: linuxLines, trimPriority: 2),
                (title: "[dmesg_key]", lines: dmesgLines, trimPriority: 1),
            ]
        )
    }

    private static func buildStockSummary(
        clientInfo: String,
        files: [BootLogFile],
        bootConfig: String?,
        dtbs: [FDTInspection]
    ) -> String {
        let fileList = formatSummaryFilesList(files)
        let headerLines = [
            summaryHeader,
            "[client]",
            "app=\(clientInfo)",
            "[card]",
            "kind=stock-card",
            "stage=\(BootLogStage.stockCard.rawValue)",
            "overrides=none",
            "files=\(fileList)",
        ].map(BootLogRedactor.redact)

        var dtbLines: [String] = []
        if let bootConfig {
            dtbLines.append("boot_cfg=\(bootConfig)")
        }
        if dtbs.isEmpty {
            dtbLines.append("dtb=NONE")
        } else {
            for (idx, dtb) in dtbs.enumerated() {
                dtbLines.append(contentsOf: dtb.summaryLines(index: idx))
            }
        }
        dtbLines = dtbLines.map(BootLogRedactor.redact)

        return assembleWithBudget(
            fixedHead: headerLines,
            sections: [
                (title: "[stock_dtb]", lines: dtbLines, trimPriority: 1)
            ]
        )
    }

    private static func buildUBootSummaryLines(uboot: UBootLogInfo?, emmcDTBs: [FDTInspection]) -> [String] {
        guard let uboot else {
            return ["uboot.log=MISSING"]
        }
        var lines: [String] = []
        if uboot.formatVersion == 1 {
            lines.append("format=v1")
        }
        if let stage = uboot.gizletStage { lines.append("gizlet_stage=\(stage)") }
        let line1 = [
            uboot.hwrev.map { "hwrev=\($0)" },
            uboot.gizletEMMC.map { "gizlet_emmc=\($0)" },
            uboot.gizletLCDRst.map { "gizlet_lcd_rst=\($0)" },
        ].compactMap { $0 }.joined(separator: " ")
        if !line1.isEmpty { lines.append(line1) }

        let line2 = [
            uboot.gizletSelectMode.map { "gizlet_select_mode=\($0)" },
            uboot.gizletSelectFile.map { "gizlet_select_file=\($0)" },
            uboot.gizletSelection.map { "gizlet_selection=\($0)" },
            uboot.gizletDTB.map { "gizlet_dtb=\($0)" },
            uboot.dtbName.map { "dtb_name=\($0)" },
        ].compactMap { $0 }.joined(separator: " ")
        if !line2.isEmpty { lines.append(line2) }

        if let diag = uboot.gizletDiag, !diag.isEmpty, uboot.formatVersion == 1 {
            lines.append("gizlet_diag=\(diag)")
        }

        // Preserve v2 sections cleanly
        for sec in uboot.sectionOrder {
            guard let secLines = uboot.sections[sec], !secLines.isEmpty else { continue }
            switch sec {
            case "soc", "pmic", "adc":
                lines.append(secLines.joined(separator: " "))
            case "emmc":
                lines.append("emmc: " + secLines.joined(separator: " "))
            case "gpio":
                for gl in secLines { lines.append(gl) }
            case "emmc_dtb":
                lines.append("emmc_dtb: " + secLines.joined(separator: " "))
            default:
                for sl in secLines { lines.append("\(sec): \(sl)") }
            }
        }

        if let bootargs = uboot.bootargs, !bootargs.isEmpty {
            lines.append("bootargs=\(bootargs.prefix(240))")
        }

        // Include desktop FDTInspector results for any emmc-*.dtb found on GIZLETBOOT
        for (idx, dtb) in emmcDTBs.enumerated() {
            lines.append(contentsOf: dtb.summaryLines(index: idx))
        }

        return lines.isEmpty ? ["uboot.log=EMPTY"] : lines
    }

    private static func buildLinuxSummaryLines(stage: BootLogStage, uboot: UBootLogInfo?, linux: LinuxBootLogInfo?) -> [String] {
        guard let linux else {
            switch stage {
            case .stage0NoBootLog:
                return ["gizlet.log=MISSING"]
            case .stage1UBootHalt:
                let reason = uboot?.gizletStage ?? "halted"
                return ["gizlet.log=MISSING (halted in U-Boot: \(reason))"]
            case .stage1UBootOnly:
                return ["gizlet.log=MISSING (kernel stalled before save-boot-log)"]
            case .stage2LinuxBooted, .stockCard:
                return ["gizlet.log=MISSING"]
            }
        }

        var lines: [String] = []
        var emittedKeys = Set<String>()
        if !linux.diagSummaryLines.isEmpty {
            for rawLine in linux.diagSummaryLines {
                var line = rawLine
                if let eq = line.firstIndex(of: "=") {
                    let key = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
                    let val = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                    emittedKeys.insert(key)
                    if key == "usb" && !linux.usbDevices.isEmpty {
                        line = "usb=\(linux.usbDevices.joined(separator: ","))"
                    } else if key == "audio" && val.caseInsensitiveCompare("none") == .orderedSame && !linux.audioCards.isEmpty {
                        line = "audio=\(linux.audioCards.joined(separator: ","))"
                    } else if key == "failed_units" && !linux.failedUnits.isEmpty {
                        var merged: [String] = []
                        if val.caseInsensitiveCompare("none") != .orderedSame {
                            for item in val.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !item.isEmpty {
                                if !merged.contains(item) { merged.append(item) }
                            }
                        }
                        for unit in linux.failedUnits where !merged.contains(unit) {
                            merged.append(unit)
                        }
                        if !merged.isEmpty {
                            line = "failed_units=\(merged.joined(separator: ","))"
                        }
                    }
                }
                lines.append(line)
            }
        } else {
            if let osVer = linux.osVersion { lines.append("os_version=\(osVer)"); emittedKeys.insert("os_version") }
            if let model = linux.machineModel { lines.append("machine_model=\(model)"); emittedKeys.insert("machine_model") }
            if let kernel = linux.kernelVersion { lines.append("kernel=\(kernel)"); emittedKeys.insert("kernel") }
            if let dsi = linux.dsiProbe { lines.append("dsi_probe=\(dsi)"); emittedKeys.insert("dsi_probe") }
        }

        if !linux.drmStatus.isEmpty || linux.backlight != nil {
            var parts: [String] = []
            if !linux.drmStatus.isEmpty { parts.append("drm=\(linux.drmStatus.joined(separator: ","))") }
            if let bl = linux.backlight { parts.append("backlight=\(bl)") }
            let joined = parts.joined(separator: " ")
            if !emittedKeys.contains("drm") {
                lines.append(joined)
                emittedKeys.insert("drm")
            }
        }

        var tailParts: [String] = []
        if !linux.audioCards.isEmpty && !emittedKeys.contains("audio") {
            tailParts.append("audio=\(linux.audioCards.joined(separator: ","))")
        }
        if !linux.usbDevices.isEmpty && !emittedKeys.contains("usb") {
            tailParts.append("usb=\(linux.usbDevices.joined(separator: ","))")
        }
        if !emittedKeys.contains("failed_units") {
            let failedText = linux.failedUnits.isEmpty ? "none" : linux.failedUnits.joined(separator: ",")
            tailParts.append("failed_units=\(failedText)")
        }
        if let dataStatus = linux.dataMountsStatus { tailParts.append("data=\(dataStatus)") }
        if !tailParts.isEmpty {
            lines.append(tailParts.joined(separator: " "))
        }

        if !linux.wifiPower.isEmpty {
            lines.append("wifi_power=\(linux.wifiPower.joined(separator: ","))")
        }
        if !linux.iwdErrors.isEmpty {
            lines.append("iwd_err=\(linux.iwdErrors.joined(separator: "; "))")
        }

        return lines.isEmpty ? ["gizlet.log=PRESENT"] : lines
    }

    private static func buildDmesgSummaryLines(stage: BootLogStage, uboot: UBootLogInfo?, linux: LinuxBootLogInfo?, hasEMMCDTB: Bool) -> [String] {
        if let linux, !linux.keyDmesgLines.isEmpty {
            return linux.keyDmesgLines
        }
        switch stage {
        case .stage0NoBootLog:
            return ["(no logs written to GIZLETBOOT; fault occurred before U-Boot)"]
        case .stage1UBootHalt:
            if uboot?.gizletStage?.lowercased() == "low-battery" {
                return ["(charge battery >= 3.6V or plug USB power and retry)"]
            }
            return ["(U-Boot halted at stage=\(uboot?.gizletStage ?? "unknown"))"]
        case .stage1UBootOnly:
            if hasEMMCDTB {
                return ["(open folder to share emmc-0.dtb, or restore default clocks if customized and boot once more)"]
            }
            return ["(restore default clocks if customized, or share uboot.log summary)"]
        case .stage2LinuxBooted:
            return ["(no key dmesg warnings)"]
        case .stockCard:
            return []
        }
    }

    private static func assembleWithBudget(
        fixedHead: [String],
        sections: [(title: String, lines: [String], trimPriority: Int)]
    ) -> String {
        var mutableSections = sections

        func render(_ secs: [(title: String, lines: [String], trimPriority: Int)]) -> String {
            var out = fixedHead
            for sec in secs {
                out.append(sec.title)
                out.append(contentsOf: sec.lines)
            }
            out.append(summaryFooter)
            return out.joined(separator: "\n")
        }

        var text = render(mutableSections)
        if text.count <= maxSummaryLength {
            return text
        }

        // Trim sections in ascending trimPriority order (1 = trimmed first)
        let trimOrder = mutableSections.indices.sorted { mutableSections[$0].trimPriority < mutableSections[$1].trimPriority }
        for secIdx in trimOrder {
            var trimmedAny = false
            while text.count > maxSummaryLength && mutableSections[secIdx].lines.count > 1 {
                mutableSections[secIdx].lines.removeLast()
                trimmedAny = true
                text = render(mutableSections)
            }
            if trimmedAny {
                let marker = "...(truncated)"
                if mutableSections[secIdx].lines.last != marker {
                    mutableSections[secIdx].lines.append(marker)
                    text = render(mutableSections)
                    while text.count > maxSummaryLength && mutableSections[secIdx].lines.count > 1 {
                        mutableSections[secIdx].lines.remove(at: mutableSections[secIdx].lines.count - 2)
                        text = render(mutableSections)
                    }
                }
            }
            if text.count <= maxSummaryLength {
                return text
            }
        }

        // Hard fallback: guarantee <= maxSummaryLength while preserving header and footer
        let suffix = "\n...(truncated)\n\(summaryFooter)"
        let allowedBody = max(0, maxSummaryLength - suffix.count)
        let bodyOnly = text.hasSuffix("\n\(summaryFooter)")
            ? String(text.dropLast(summaryFooter.count + 1))
            : text
        let cut = String(bodyOnly.prefix(allowedBody))
        return cut + suffix
    }
}

// MARK: - Safe Volume Filesystem Guard (No Symlink / Traversal Escape)

private struct SafeVolumeFS {
    struct FileMeta {
        var url: URL
        var relativePath: String
        var size: UInt64
        var modifiedAt: Date?
    }

    let volume: BootLogVolume
    private let canonicalRoot: URL
    private let rootPrefix: String

    init(volume: BootLogVolume) {
        self.volume = volume
        let resolved = volume.mountPoint.resolvingSymlinksInPath().standardizedFileURL
        self.canonicalRoot = resolved
        self.rootPrefix = resolved.path.hasSuffix("/") ? resolved.path : resolved.path + "/"
    }

    /// Resolves a relative path inside the volume case-insensitively while verifying every
    /// component via `lstat` is non-symlink and stays strictly inside `canonicalRoot`.
    func locateRegularFile(relativePath: String) -> FileMeta? {
        let components = relativePath.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return nil }
        for part in components {
            if part.isEmpty || part == "." || part == ".." || part.contains("\0") { return nil }
        }

        var currentURL = canonicalRoot
        var matchedComponents: [String] = []
        let fm = FileManager.default

        for (index, component) in components.enumerated() {
            let isLast = index == components.count - 1
            guard let names = try? fm.contentsOfDirectory(atPath: currentURL.path) else { return nil }
            guard let matched = names.first(where: { $0.caseInsensitiveCompare(component) == .orderedSame }) else {
                return nil
            }
            let nextURL = currentURL.appendingPathComponent(matched, isDirectory: !isLast)
            var st = stat()
            guard lstat(nextURL.path, &st) == 0 else { return nil }
            let fileType = st.st_mode & S_IFMT
            if isLast {
                guard fileType == S_IFREG else { return nil }
                guard isStrictlyInsideRoot(nextURL) else { return nil }
                let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
                matchedComponents.append(matched)
                return FileMeta(
                    url: nextURL,
                    relativePath: matchedComponents.joined(separator: "/"),
                    size: UInt64(max(0, st.st_size)),
                    modifiedAt: modDate
                )
            } else {
                guard fileType == S_IFDIR else { return nil }
                guard isStrictlyInsideRoot(nextURL) else { return nil }
                matchedComponents.append(matched)
                currentURL = nextURL
            }
        }
        return nil
    }

    func listRootRegularFiles() -> [FileMeta] {
        listRegularFiles(inSubdirectory: "", suffix: nil)
    }

    func hasSubdirectory(named name: String) -> Bool {
        guard isSafeRootFileName(name),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: canonicalRoot.path),
              let match = entries.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            return false
        }
        let next = canonicalRoot.appendingPathComponent(match, isDirectory: true)
        var st = stat()
        return lstat(next.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR && isStrictlyInsideRoot(next)
    }

    func listRegularFiles(inSubdirectory sub: String, suffix: String?) -> [FileMeta] {
        let fm = FileManager.default
        let dirURL: URL
        let prefixComponents: [String]

        if sub.isEmpty {
            var st = stat()
            guard lstat(canonicalRoot.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return [] }
            dirURL = canonicalRoot
            prefixComponents = []
        } else {
            let parts = sub.split(separator: "/").map(String.init)
            var cur = canonicalRoot
            var matchedParts: [String] = []
            for part in parts {
                guard !part.isEmpty, part != ".", part != "..", !part.contains("\0"),
                      let entries = try? fm.contentsOfDirectory(atPath: cur.path),
                      let match = entries.first(where: { $0.caseInsensitiveCompare(part) == .orderedSame }) else {
                    return []
                }
                let next = cur.appendingPathComponent(match, isDirectory: true)
                var st = stat()
                guard lstat(next.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, isStrictlyInsideRoot(next) else {
                    return []
                }
                cur = next
                matchedParts.append(match)
            }
            dirURL = cur
            prefixComponents = matchedParts
        }

        guard let entries = try? fm.contentsOfDirectory(atPath: dirURL.path) else { return [] }
        let lowerSuffix = suffix?.lowercased()
        var results: [FileMeta] = []

        for entry in entries.sorted() {
            if entry.hasPrefix(".") { continue }
            if let lowerSuffix, !entry.lowercased().hasSuffix(lowerSuffix) { continue }
            let fileURL = dirURL.appendingPathComponent(entry, isDirectory: false)
            var st = stat()
            guard lstat(fileURL.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
            guard isStrictlyInsideRoot(fileURL) else { continue }
            let rel = (prefixComponents + [entry]).joined(separator: "/")
            let modDate = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec))
            results.append(FileMeta(url: fileURL, relativePath: rel, size: UInt64(max(0, st.st_size)), modifiedAt: modDate))
        }
        return results
    }

    func readRegularFile(relativePath: String, limit: Int, truncate: Bool = false, keepTail: Bool = false) throws -> Data {
        guard let meta = locateRegularFile(relativePath: relativePath) else {
            throw BootLogsError.unsafePath(relativePath)
        }
        // Walk each path segment from canonicalRoot using openat(..., O_NOFOLLOW) so
        // neither intermediate directories nor the final file can be swapped for symlinks.
        let segments = meta.relativePath.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { throw BootLogsError.unsafePath(relativePath) }

        var dirFD = open(canonicalRoot.path, O_RDONLY | O_DIRECTORY)
        guard dirFD >= 0 else {
            throw BootLogsError.io("Cannot open volume \(volume.name): \(String(cString: strerror(errno)))")
        }
        defer { if dirFD >= 0 { close(dirFD) } }

        for dirSeg in segments.dropLast() {
            let nextFD = openat(dirFD, dirSeg, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            guard nextFD >= 0 else {
                if errno == ELOOP || errno == ENOTDIR { throw BootLogsError.unsafePath(relativePath) }
                throw BootLogsError.io("Cannot open directory \(dirSeg): \(String(cString: strerror(errno)))")
            }
            close(dirFD)
            dirFD = nextFD
        }

        let fileName = segments.last!
        let fd = openat(dirFD, fileName, O_RDONLY | O_NOFOLLOW)
        guard fd >= 0 else {
            if errno == ELOOP { throw BootLogsError.unsafePath(relativePath) }
            throw BootLogsError.io("Cannot read \(relativePath): \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw BootLogsError.unsafePath(relativePath)
        }
        if !truncate && st.st_size > Int64(limit) {
            throw BootLogsError.fileTooLarge(relativePath, limit)
        }

        var trimmedHead = false
        if truncate && keepTail && st.st_size > Int64(limit) {
            let offset = off_t(st.st_size - Int64(limit))
            if lseek(fd, offset, SEEK_SET) >= 0 {
                trimmedHead = true
            }
        }

        var data = Data()
        let chunkSize = 65_536
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        while data.count < limit {
            let toRead = min(chunkSize, limit - data.count)
            let n = read(fd, &buffer, toRead)
            if n < 0 {
                if errno == EINTR { continue }
                throw BootLogsError.io("Read error on \(relativePath): \(String(cString: strerror(errno)))")
            }
            if n == 0 { break }
            data.append(buffer, count: n)
        }
        if !truncate {
            var extra: UInt8 = 0
            let more = read(fd, &extra, 1)
            if more > 0 {
                throw BootLogsError.fileTooLarge(relativePath, limit)
            }
        }
        if trimmedHead {
            // Drop any partial first line when seeking mid-file so redaction never misses a split token.
            if let nl = data.prefix(65_536).firstIndex(of: 0x0A), nl < data.index(before: data.endIndex) {
                data = Data(data[data.index(after: nl)..<data.endIndex])
            } else {
                var start = data.startIndex
                while start < data.endIndex && (data[start] & 0xC0) == 0x80 {
                    start = data.index(after: start)
                }
                if start > data.startIndex {
                    data = Data(data[start..<data.endIndex])
                }
            }
        }
        return data
    }

    /// Opens the volume root directory once, validates the mounted filesystem (`fstatfs`
    /// writability, expected partition device, and mount point) and live medium identity,
    /// then retains that exact `dirFD` for the entire mutation.
    func withValidatedWritableRoot<T>(verifyIdentity: (() -> Bool)? = nil, _ body: (Int32) throws -> T) throws -> T {
        guard volume.isGizletBoot, volume.isWritable else {
            throw BootLogsError.readOnlyVolume(volume.name)
        }
        let dirFD = open(canonicalRoot.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            if errno == ELOOP { throw BootLogsError.unsafePath(volume.name) }
            throw BootLogsError.io("Cannot open volume \(volume.name): \(String(cString: strerror(errno)))")
        }
        defer { close(dirFD) }

        var fsStat = statfs()
        guard fstatfs(dirFD, &fsStat) == 0 else {
            throw BootLogsError.io("Cannot inspect filesystem for \(volume.name): \(String(cString: strerror(errno)))")
        }
        if (fsStat.f_flags & UInt32(MNT_RDONLY)) != 0 {
            throw BootLogsError.readOnlyVolume(volume.name)
        }

        if let expectedPartition = volume.partitionBSDName {
            let mountedFrom = withUnsafePointer(to: &fsStat.f_mntfromname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            let mountedOn = withUnsafePointer(to: &fsStat.f_mntonname) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
            }
            let expectedDevice = expectedPartition.hasPrefix("/dev/") ? expectedPartition : "/dev/\(expectedPartition)"
            let resolvedMountOn = URL(fileURLWithPath: mountedOn).resolvingSymlinksInPath().standardizedFileURL.path
            guard mountedFrom == expectedDevice, resolvedMountOn == canonicalRoot.path else {
                throw BootLogsError.cardChanged(volume.name)
            }
        }

        if let verifyIdentity {
            guard verifyIdentity() else {
                throw BootLogsError.cardChanged(volume.name)
            }
        } else if let expectedIdentity = volume.diskIdentity {
            guard Self.verifyLiveDiskIdentity(expectedIdentity, expectedPartition: volume.partitionBSDName, expectedRoot: canonicalRoot) else {
                throw BootLogsError.cardChanged(volume.name)
            }
        }

        return try body(dirFD)
    }

    func listRootEntryNames(in dirFD: Int32) throws -> [String] {
        let dupFD = dup(dirFD)
        guard dupFD >= 0 else {
            throw BootLogsError.io("Cannot read directory \(volume.name): \(String(cString: strerror(errno)))")
        }
        guard let dir = fdopendir(dupFD) else {
            let err = errno
            close(dupFD)
            throw BootLogsError.io("Cannot read directory \(volume.name): \(String(cString: strerror(err)))")
        }
        defer { closedir(dir) }
        rewinddir(dir)

        var names: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            names.append(name)
        }
        return names
    }

    func writeRegularFileInSubdirectory(dirName: String, fileName: String, data: Data, in dirFD: Int32) throws {
        guard isSafeRootFileName(dirName) else { throw BootLogsError.unsafePath(dirName) }
        guard isSafeRootFileName(fileName) else { throw BootLogsError.unsafePath(fileName) }
        let entries = try listRootEntryNames(in: dirFD)
        guard let matchedDir = entries.first(where: { $0.caseInsensitiveCompare(dirName) == .orderedSame }) else {
            throw BootLogsError.io("Missing \(dirName)/ directory on \(volume.name)")
        }
        var dirSt = stat()
        guard fstatat(dirFD, matchedDir, &dirSt, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw BootLogsError.io("Cannot inspect \(matchedDir): \(String(cString: strerror(errno)))")
        }
        guard (dirSt.st_mode & S_IFMT) == S_IFDIR else {
            throw BootLogsError.unsafePath(matchedDir)
        }
        let subFD = openat(dirFD, matchedDir, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard subFD >= 0 else {
            if errno == ELOOP || errno == ENOTDIR { throw BootLogsError.unsafePath(matchedDir) }
            throw BootLogsError.io("Cannot open \(matchedDir): \(String(cString: strerror(errno)))")
        }
        defer { close(subFD) }

        let subEntries = try listRootEntryNames(in: subFD)
        let targetName = subEntries.first(where: { $0.caseInsensitiveCompare(fileName) == .orderedSame }) ?? fileName
        var fileSt = stat()
        if fstatat(subFD, targetName, &fileSt, AT_SYMLINK_NOFOLLOW) == 0 {
            guard (fileSt.st_mode & S_IFMT) == S_IFREG else {
                throw BootLogsError.unsafePath("\(matchedDir)/\(targetName)")
            }
        }
        let fd = openat(subFD, targetName, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0o644)
        guard fd >= 0 else {
            if errno == ELOOP { throw BootLogsError.unsafePath("\(matchedDir)/\(targetName)") }
            if errno == EROFS { throw BootLogsError.readOnlyVolume(volume.name) }
            throw BootLogsError.io("Cannot write \(matchedDir)/\(targetName): \(String(cString: strerror(errno)))")
        }
        defer { close(fd) }

        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let n = write(fd, base.advanced(by: written), raw.count - written)
                if n < 0 {
                    if errno == EINTR { continue }
                    if errno == EROFS { throw BootLogsError.readOnlyVolume(volume.name) }
                    throw BootLogsError.io("Cannot write \(matchedDir)/\(targetName): \(String(cString: strerror(errno)))")
                }
                guard n > 0 else {
                    throw BootLogsError.io("Short write on \(matchedDir)/\(targetName)")
                }
                written += n
            }
        }
        _ = fsync(fd)
    }

    @discardableResult
    func deleteRootFileIfPresent(named name: String, in dirFD: Int32, rootEntries: [String]? = nil) throws -> String? {
        guard isSafeRootFileName(name) else { throw BootLogsError.unsafePath(name) }
        let entries = try rootEntries ?? listRootEntryNames(in: dirFD)
        guard let matched = entries.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            return nil
        }
        var st = stat()
        guard fstatat(dirFD, matched, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else {
            throw BootLogsError.unsafePath(matched)
        }
        guard unlinkat(dirFD, matched, 0) == 0 else {
            if errno == ENOENT { return nil }
            if errno == EROFS { throw BootLogsError.readOnlyVolume(volume.name) }
            throw BootLogsError.io("Cannot remove \(matched): \(String(cString: strerror(errno)))")
        }
        return matched
    }

    /// Deletes a regular non-symlink file in `dirFD` by exact entry name; safely skips non-regular files and symlinks.
    @discardableResult
    func deleteRegularFileIfPresent(named name: String, in dirFD: Int32) throws -> String? {
        guard isSafeRootFileName(name) else { return nil }
        var st = stat()
        guard fstatat(dirFD, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        guard unlinkat(dirFD, name, 0) == 0 else {
            if errno == ENOENT { return nil }
            if errno == EROFS { throw BootLogsError.readOnlyVolume(volume.name) }
            throw BootLogsError.io("Cannot remove \(name): \(String(cString: strerror(errno)))")
        }
        return name
    }

    /// Removes matching depth-1 regular files inside a non-symlink subdirectory of `dirFD`,
    /// then removes the subdirectory itself if it becomes empty. Never follows symlinks or recurses.
    func clearRegularFilesInSubdirectory(named dirName: String, in dirFD: Int32, shouldDelete: (String) -> Bool) throws -> [String] {
        guard isSafeRootFileName(dirName) else { return [] }
        var st = stat()
        guard fstatat(dirFD, dirName, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return [] }
        guard (st.st_mode & S_IFMT) == S_IFDIR else { return [] }

        let subFD = openat(dirFD, dirName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard subFD >= 0 else {
            if errno == ELOOP || errno == ENOTDIR || errno == ENOENT { return [] }
            throw BootLogsError.io("Cannot open \(dirName): \(String(cString: strerror(errno)))")
        }

        var removed: [String] = []
        do {
            let children = try listRootEntryNames(in: subFD)
            for child in children.sorted() where shouldDelete(child) {
                if let deleted = try deleteRegularFileIfPresent(named: child, in: subFD) {
                    removed.append("\(dirName)/\(deleted)")
                }
            }
            close(subFD)
        } catch {
            close(subFD)
            throw error
        }

        // Remove the diagnostics directory only when empty; preserve it if protected files, subdirs, or symlinks remain.
        if unlinkat(dirFD, dirName, AT_REMOVEDIR) != 0 {
            let err = errno
            if err != ENOTEMPTY && err != EEXIST && err != ENOENT && err != EBUSY {
                if err == EROFS { throw BootLogsError.readOnlyVolume(volume.name) }
                throw BootLogsError.io("Cannot remove \(dirName): \(String(cString: strerror(err)))")
            }
        }
        return removed
    }

    private static func verifyLiveDiskIdentity(_ expected: DiskIdentity, expectedPartition: String?, expectedRoot: URL) -> Bool {
        guard let session = DASessionCreate(kCFAllocatorDefault),
              let wholeDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, expected.bsdName),
              let desc = DADiskCopyDescription(wholeDisk) as? [CFString: Any] else {
            return false
        }
        let appearance = (desc["DAAppearanceTime" as CFString] as? NSNumber)?.doubleValue ?? 0
        let size = (desc[kDADiskDescriptionMediaSizeKey] as? NSNumber)?.uint64Value ?? 0
        let mediaName = desc[kDADiskDescriptionMediaNameKey] as? String
        let writable = desc[kDADiskDescriptionMediaWritableKey] as? Bool ?? false
        let liveIdentity = DiskIdentity(bsdName: expected.bsdName, appearanceTime: appearance, size: size, mediaName: mediaName)
        guard liveIdentity == expected, writable else { return false }

        if let expectedPartition {
            let barePartition = expectedPartition.hasPrefix("/dev/") ? String(expectedPartition.dropFirst(5)) : expectedPartition
            guard barePartition.hasPrefix(expected.bsdName + "s"),
                  let partDisk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, barePartition),
                  let partDesc = DADiskCopyDescription(partDisk) as? [CFString: Any],
                  let volName = partDesc[kDADiskDescriptionVolumeNameKey] as? String,
                  volName.caseInsensitiveCompare(CardBootLogs.gizletBootVolumeName) == .orderedSame,
                  let mountURL = partDesc[kDADiskDescriptionVolumePathKey] as? URL,
                  mountURL.resolvingSymlinksInPath().standardizedFileURL.path == expectedRoot.path else {
                return false
            }
        }
        return true
    }

    private func isSafeRootFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    private func isStrictlyInsideRoot(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL.path
        return resolved.hasPrefix(rootPrefix) && resolved.count > rootPrefix.count
    }
}

// MARK: - Minimal Pure-Swift ZIP Writer (zlib DEFLATE / STORE)

private enum SimpleZipWriter {
    static func build(entries: [(name: String, data: Data)]) throws -> Data {
        var out = Data()
        var centralDirectory = Data()

        func appendU16(_ value: UInt16, to data: inout Data) {
            data.append(contentsOf: [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
        }
        func appendU32(_ value: UInt32, to data: inout Data) {
            data.append(contentsOf: [
                UInt8(value & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 24) & 0xFF),
            ])
        }

        let (dosTime, dosDate) = currentDOSTimestamp()

        for entry in entries {
            let nameBytes = Data(entry.name.utf8)
            guard nameBytes.count <= Int(UInt16.max) else {
                throw BootLogsError.io("ZIP entry name too long: \(entry.name)")
            }
            let raw = entry.data
            let crc = raw.withUnsafeBytes { buf -> UInt32 in
                guard let base = buf.bindMemory(to: Bytef.self).baseAddress else { return 0 }
                return UInt32(crc32(0, base, uInt(buf.count)))
            }

            let method: UInt16
            let payload: Data
            if !raw.isEmpty, let deflated = deflateRaw(raw), deflated.count < raw.count {
                method = 8
                payload = deflated
            } else {
                method = 0
                payload = raw
            }

            let localOffset = UInt32(out.count)
            // Local file header
            appendU32(0x0403_4B50, to: &out)
            appendU16(20, to: &out)             // version needed
            appendU16(0x0800, to: &out)         // UTF-8 filename flag
            appendU16(method, to: &out)
            appendU16(dosTime, to: &out)
            appendU16(dosDate, to: &out)
            appendU32(crc, to: &out)
            appendU32(UInt32(payload.count), to: &out)
            appendU32(UInt32(raw.count), to: &out)
            appendU16(UInt16(nameBytes.count), to: &out)
            appendU16(0, to: &out)              // extra len
            out.append(nameBytes)
            out.append(payload)

            // Central directory header
            appendU32(0x0201_4B50, to: &centralDirectory)
            appendU16(0x031E, to: &centralDirectory) // UNIX + ZIP 3.0
            appendU16(20, to: &centralDirectory)
            appendU16(0x0800, to: &centralDirectory)
            appendU16(method, to: &centralDirectory)
            appendU16(dosTime, to: &centralDirectory)
            appendU16(dosDate, to: &centralDirectory)
            appendU32(crc, to: &centralDirectory)
            appendU32(UInt32(payload.count), to: &centralDirectory)
            appendU32(UInt32(raw.count), to: &centralDirectory)
            appendU16(UInt16(nameBytes.count), to: &centralDirectory)
            appendU16(0, to: &centralDirectory) // extra len
            appendU16(0, to: &centralDirectory) // comment len
            appendU16(0, to: &centralDirectory) // disk start
            appendU16(0, to: &centralDirectory) // internal attrs
            appendU32(0o100644 << 16, to: &centralDirectory) // external attrs
            appendU32(localOffset, to: &centralDirectory)
            centralDirectory.append(nameBytes)
        }

        let centralOffset = UInt32(out.count)
        out.append(centralDirectory)

        // End of central directory record
        appendU32(0x0605_4B50, to: &out)
        appendU16(0, to: &out)
        appendU16(0, to: &out)
        appendU16(UInt16(entries.count), to: &out)
        appendU16(UInt16(entries.count), to: &out)
        appendU32(UInt32(centralDirectory.count), to: &out)
        appendU32(centralOffset, to: &out)
        appendU16(0, to: &out)
        return out
    }

    private static func deflateRaw(_ data: Data) -> Data? {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -15,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(data.count))) + 64
        var output = [UInt8](repeating: 0, count: bound)
        var input = [UInt8](data)
        let status: Int32 = input.withUnsafeMutableBufferPointer { inBuf in
            output.withUnsafeMutableBufferPointer { outBuf in
                stream.next_in = inBuf.baseAddress
                stream.avail_in = uInt(inBuf.count)
                stream.next_out = outBuf.baseAddress
                stream.avail_out = uInt(outBuf.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return nil }
        return Data(output.prefix(Int(stream.total_out)))
    }

    private static func currentDOSTimestamp() -> (time: UInt16, date: UInt16) {
        let cal = Calendar(identifier: .gregorian)
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        let year = max(1980, min(2107, c.year ?? 2026))
        let month = max(1, min(12, c.month ?? 1))
        let day = max(1, min(31, c.day ?? 1))
        let hour = max(0, min(23, c.hour ?? 0))
        let minute = max(0, min(59, c.minute ?? 0))
        let second = max(0, min(59, c.second ?? 0))
        let dosTime = UInt16((hour << 11) | (minute << 5) | (second >> 1))
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (dosTime, dosDate)
    }
}
