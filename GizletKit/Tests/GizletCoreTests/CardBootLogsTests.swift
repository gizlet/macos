import Foundation
@testable import GizletCore
import Testing

@Suite struct CardBootLogsTests {
    private let sampleUBootV2 = """
    # GIZLET UBOOT LOG v2
    gizlet_stage=booti
    hwrev=rg351v
    dtb_name=rk3326-anbernic-rg351v.dtb
    gizlet_emmc=yes
    gizlet_lcd_rst=d3
    gizlet_selection=r36max-1024
    gizlet_dtb=r36max-1024.dtb
    gizlet_diag=adc0=510 adc2=1020 emmc_rc=0 emmc_mb=7456 lcd_rst=FL
    bootargs=console=ttyS2,1500000n8 vt.global_cursor_default=0 root=/dev/mmcblk1p2 rootfstype=squashfs rootwait ro

    [soc]
    soc=px30 ddr_grf_con1=0x00000000
    ram_mb=1024 ddr_os2=0x30200106 ddr_os3=0x00000000

    [pmic]
    pmic_id=8170 on_src=0x40 off_src=0x08 vbat_mv=3942 dc_det=0
    i2c0_addrs=0x20

    [adc]
    adc0=510 adc1=502 adc2=1020

    [emmc]
    present=yes rc=0 mb=7456 cid=15:AJTD4R:07
    parts=p1:fat:128M,p2:ext4:3200M,p3:fat:4100M
    dtbs_found=1 saved=emmc-0.dtb

    [gpio]
    rst=FLFF pwr=FLF- amux=LFLL audio=FF misc=FFLF
    gpio0_safe=A2:F B5:F B7:F C1:F
    gpio2_map=FFFFFFFF FFFLF-LF FFFFFLFF
    gpio3_map=FFFLFFLF FFFFFFFL FFFFFFFF FFFLFFFF

    [emmc_dtb]
    src=p1:/rk3326-r36s-linux.dtb size=91479 crc32=a41c920b
    model=R36S V12 Clone 8GB eMCP Panel 5
    panel=rst:3D3(L) pwr:3A3(H) seq:370B/crc=34cf1911 amux:2B3 ext_amp:no
    """

    private let sampleUBootV1 = """
    bootargs=console=ttyS2,1500000n8 vt.global_cursor_default=0 root=/dev/mmcblk1p2 ro
    dtb_name=rk3326-anbernic-rg351v.dtb
    gizlet_diag=adc0=509 adc2=1020 emmc_rc=init:-95 emmc_mb=0 lcd_rst=FL
    gizlet_dtb=g80c.dtb
    gizlet_emmc=no
    gizlet_lcd_rst=d3
    gizlet_selection=g80c
    gizlet_stage=booti
    hwrev=rg351v
    """

    private let sampleGizletLog = """
    == Gizlet OS diag summary
    os_version=Gizlet OS v0.5.12
    machine_model=Game Console G80C
    dsi_probe=display ID fe 52 02 (04=3 da..dc=0), using default profile
    == Gizlet OS boot log
    Linux gizlet 7.1.2 #1 SMP PREEMPT aarch64 GNU/Linux
    console=ttyS2,1500000n8
    == Gizlet OS services
    0 loaded units listed.
    data mounts ready
    == display and input
    /sys/class/drm/card0-DSI-1/status: connected
    /sys/class/drm/card0-DSI-1/enabled: enabled
    /sys/class/backlight/backlight/brightness: 200
    /sys/class/backlight/backlight/bl_power: 0
    event0 event1
    == dmesg
    [    0.000000] Machine model: Game Console G80C
    [    1.842100] panel-generic-dsi ff450000.dsi.0: display ID fe 52 02 (04=3 da..dc=0), using default profile
    [    2.118000] rockchip-drm display-subsystem: bound ff450000.dsi
    [    4.305000] input: r36s_Gamepad as /devices/platform/joypad/input/input1
    [    5.001000] wlan0: ipv4=192.168.1.42 mac=aa:bb:cc:dd:ee:ff ssid=MyHomeNet psk=supersecret
    """

    private let sampleGizletLateLog = """
    == Gizlet OS state 15 s after boot
    == sound cards
     0 [G80C           ]: simple-card - G80C
    == usb devices
    usb1: 1d6b:0002 speed=480 Linux Foundation 2.0 root hub
    1-1: 0bda:8179 speed=480 Realtek 802.11n NIC
    == network
    2: wlan0: <BROADCAST,MULTICAST,UP>
        link/ether aa:bb:cc:dd:ee:ff brd ff:ff:ff:ff:ff:ff
        inet 192.168.1.42/24 brd 192.168.1.255 scope global wlan0
        inet6 fe80::1a2b:3c4d:5e6f:7890/64 scope link
    == processes
    123 S 00:01 iwctl --passphrase MyWifiPassword station wlan0 connect MySecretSSID
    124 S 00:01 /usr/bin/gizlet-ssh ssh-password RootSecret123
    """

    private func makeVolumeDir(_ name: String) throws -> BootLogVolume {
        let root = try temporaryDirectory("bootlogs")
        let volDir = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: volDir, withIntermediateDirectories: true)
        return BootLogVolume(name: name, kind: "msdos", mountPoint: volDir)
    }

    // MARK: - Stage Classification (All 5 Stages + v1/v2)

    @Test func classifiesStage0NoBootLog() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let report = CardBootLogs.inspect(volumes: [vol], clientInfo: "Gizlet macOS 0.6.0")

        #expect(report.isGizletCard)
        #expect(report.stage == .stage0NoBootLog)
        #expect(report.files.isEmpty)
        #expect(report.summary.hasPrefix(CardBootLogs.summaryHeader))
        #expect(report.summary.hasSuffix(CardBootLogs.summaryFooter))
        #expect(report.summary.contains("stage=STAGE_0_NO_BOOT_LOG"))
        #expect(report.summary.contains("uboot.log=MISSING"))

        // Unmounted GIZLETBOOT on DiskInfo must still be classified as Gizlet card (not stock card)
        let unmountedDisk = DiskInfo(
            bsdName: "disk9", mediaName: "SD", vendor: nil, model: nil,
            size: 32 << 30, blockSize: 512, isRemovable: true, isEjectable: true,
            isInternal: false, isWritable: true, protocolName: "USB",
            isVirtual: false, isSynthesized: false, appearanceTime: 1,
            volumes: [VolumeInfo(bsdName: "disk9s1", name: "GIZLETBOOT", kind: "msdos", mountPoint: nil)]
        )
        let unmountedReport = CardBootLogs.inspect(disk: unmountedDisk, appVersion: "0.6.0")
        #expect(unmountedReport.isGizletCard)
        #expect(unmountedReport.stage == .stage0NoBootLog)
        #expect(unmountedReport.primaryVolume == nil)
    }

    @Test func classifiesStage1UBootHaltVariants() throws {
        for haltStage in ["low-battery", "load-failed", "booti-returned"] {
            let vol = try makeVolumeDir("GIZLETBOOT")
            let log = """
            # GIZLET UBOOT LOG v2
            gizlet_stage=\(haltStage)
            hwrev=rg351v
            [pmic]
            pmic_id=8090 vbat_mv=3412 dc_det=0
            """
            try Data(log.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))

            let report = CardBootLogs.inspect(volumes: [vol])
            #expect(report.stage == .stage1UBootHalt)
            #expect(report.uboot?.formatVersion == 2)
            #expect(report.uboot?.gizletStage == haltStage)
            #expect(report.uboot?.vbatMillivolts == 3412)
            #expect(report.summary.contains("stage=STAGE_1_UBOOT_HALT"))
            #expect(report.summary.contains("vbat_mv=3412"))
        }
    }

    @Test func classifiesStage1UBootOnlyV2WithEMMCDTBAndV1Legacy() throws {
        // v2 + emmc-0.dtb + emmc-boot.txt
        let vol = try makeVolumeDir("GIZLETBOOT")
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try makeSampleG80CDTB().write(to: vol.mountPoint.appendingPathComponent("emmc-0.dtb"))
        try Data("setenv bootargs console=ttyS2\n".utf8).write(to: vol.mountPoint.appendingPathComponent("emmc-boot.txt"))

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.isGizletCard)
        #expect(report.stage == .stage1UBootOnly)
        #expect(report.uboot?.formatVersion == 2)
        #expect(report.files.map(\.displayName) == ["uboot.log", "emmc-0.dtb", "emmc-boot.txt"])
        #expect(report.files[0].isOpenable)
        #expect(!report.files[1].isOpenable)
        #expect(report.files[2].isOpenable)
        #expect(report.inspectedDTBs.count == 1)
        #expect(report.inspectedDTBs[0].panelPowerSupply?.gpio?.summary == "GPIO3_PA3(HIGH)")
        #expect(report.summary.contains("stage=STAGE_1_UBOOT_ONLY"))
        #expect(report.summary.contains("pmic_id=8170"))
        #expect(report.summary.contains("gpio3_map=FFFLFFLF"))
        #expect(report.summary.contains("dtb[0]=emmc-0.dtb"))
        #expect(report.summary.contains("norm_sha256=34cf191188f5"))

        // Legacy v1 uboot.log (with trailing NUL bytes from env export)
        let volV1 = try makeVolumeDir("GIZLETBOOT")
        var v1Bytes = Data(sampleUBootV1.utf8)
        v1Bytes.append(contentsOf: [0, 0, 0, 0])
        try v1Bytes.write(to: volV1.mountPoint.appendingPathComponent("uboot.log"))

        let reportV1 = CardBootLogs.inspect(volumes: [volV1])
        #expect(reportV1.stage == .stage1UBootOnly)
        #expect(reportV1.uboot?.formatVersion == 1)
        #expect(reportV1.uboot?.gizletSelection == "g80c")
        #expect(reportV1.uboot?.gizletDiag == "adc0=509 adc2=1020 emmc_rc=init:-95 emmc_mb=0 lcd_rst=FL")
        #expect(reportV1.summary.contains("format=v1"))
        #expect(reportV1.summary.contains("gizlet_diag=adc0=509"))
    }

    @Test func classifiesStage2LinuxBooted() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try Data(sampleGizletLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        try Data(sampleGizletLateLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-late.log"))

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.stage == .stage2LinuxBooted)
        #expect(report.files.map(\.displayName) == ["uboot.log", "gizlet.log", "gizlet-late.log"])
        #expect(report.linux?.osVersion == "Gizlet OS v0.5.12")
        #expect(report.linux?.machineModel == "Game Console G80C")
        #expect(report.linux?.audioCards == ["card0:G80C"])
        #expect(report.linux?.usbDevices == ["0bda:8179(Realtek 802.11n NIC)"])
        #expect(report.summary.contains("stage=STAGE_2_LINUX_BOOTED"))
        #expect(report.summary.contains("DSI-1:connected(enabled)"))
        #expect(report.summary.contains("audio=card0:G80C"))
        #expect(report.summary.contains("usb=0bda:8179(Realtek 802.11n NIC)"))
        // Secrets in dmesg must be redacted in summary
        #expect(!report.summary.contains("192.168.1.42"))
        #expect(!report.summary.contains("aa:bb:cc:dd:ee:ff"))
        #expect(!report.summary.contains("MyHomeNet"))
        #expect(!report.summary.contains("supersecret"))
    }

    @Test func classifiesStockCardAndParsesDTBsReadOnly() throws {
        let bootVol = try makeVolumeDir("BOOT")
        let dtbSub = bootVol.mountPoint.appendingPathComponent("dtb", isDirectory: true)
        let extlinux = bootVol.mountPoint.appendingPathComponent("extlinux", isDirectory: true)
        try FileManager.default.createDirectory(at: dtbSub, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: extlinux, withIntermediateDirectories: true)

        try makeSampleG80CDTB().write(to: bootVol.mountPoint.appendingPathComponent("rk3326-r36s-linux.dtb"))
        try makeSampleG80CDTB().write(to: dtbSub.appendingPathComponent("fallback.dtb"))
        try Data("load mmc 1:1 ${dtb_loadaddr} rk3326-r36s-linux.dtb\n".utf8)
            .write(to: bootVol.mountPoint.appendingPathComponent("boot.ini"))
        try Data("LABEL default\n  FDT /rk3326-r36s-linux.dtb\n".utf8)
            .write(to: extlinux.appendingPathComponent("extlinux.conf"))

        let report = CardBootLogs.inspect(volumes: [bootVol])
        #expect(!report.isGizletCard)
        #expect(report.stage == .stockCard)
        #expect(report.stockBootConfig == "boot.ini -> dtb=rk3326-r36s-linux.dtb")
        #expect(report.inspectedDTBs.count == 2)
        #expect(report.inspectedDTBs[0].fileName == "rk3326-r36s-linux.dtb")
        #expect(report.summary.contains("kind=stock-card"))
        #expect(report.summary.contains("stage=STOCK_CARD"))
        #expect(report.summary.contains("[stock_dtb]"))
        #expect(report.summary.contains("boot_cfg=boot.ini -> dtb=rk3326-r36s-linux.dtb"))
        #expect(report.summary.contains("panel_reset=GPIO3_PD3(LOW)"))
        #expect(report.summary.contains("power_supply=&vcc18_lcd0(GPIO3_PA3 HIGH)"))
        #expect(report.summary.contains("norm_sha256=34cf191188f5"))
    }

    // MARK: - Redaction & 4000-Char Cap

    @Test func redactsSensitivePatternsWhilePreservingHardwareFields() {
        let input = """
        os_version=Gizlet OS v0.5.12 kernel=7.1.2 cid=15:AJTD4R:07 usb=0bda:8179
        parts=p1:fat:128M,p2:ext4:3200M timing=640x480@30000k H:150,40,135 V:20,6,12
        foo::bar [    1.842] ff450000.dsi.0
        inet 192.168.1.42/24 brd 10.0.0.255
        inet6 fe80::1a2b:3c4d:5e6f:7890%wlan0/64 and 2001:db8::1 and ::1
        link/ether aa:bb:cc:dd:ee:ff and 00-11-22-33-44-55
        iwctl --passphrase "Top Secret!" station wlan0 connect HomeWiFi5G
        --passphrase=OtherPass ssh-password MyRootPass psk=WifiKey99
        SSID: MyLivingRoom ssid="Guest Net" Connected network: OfficeCorp
        path=/Users/alice/Downloads/image.img win=C:\\Users\\bob\\Desktop\\log.txt
        """

        let out = BootLogRedactor.redact(input)

        // Preserved hardware / version signals
        #expect(out.contains("v0.5.12"))
        #expect(out.contains("kernel=7.1.2"))
        #expect(out.contains("cid=15:AJTD4R:07"))
        #expect(out.contains("usb=0bda:8179"))
        #expect(out.contains("p1:fat:128M,p2:ext4:3200M"))
        #expect(out.contains("H:150,40,135 V:20,6,12"))
        #expect(out.contains("foo::bar"))
        #expect(out.contains("[    1.842]"))
        #expect(out.contains("ff450000.dsi.0"))
        #expect(out.contains(#"C:\Users\[REDACTED]\Desktop\log.txt"#))

        // Redacted secrets
        for leaked in [
            "192.168.1.42", "10.0.0.255",
            "fe80::1a2b", "2001:db8::1", "::1",
            "aa:bb:cc:dd:ee:ff", "00-11-22-33-44-55",
            "Top Secret!", "OtherPass", "MyRootPass", "WifiKey99",
            "HomeWiFi5G", "MyLivingRoom", "Guest Net", "OfficeCorp",
            "alice", "bob",
        ] {
            #expect(!out.contains(leaked), "leaked \(leaked) in:\n\(out)")
        }
        #expect(out.contains("[REDACTED_IP]"))
        #expect(out.contains("[REDACTED_IPV6]"))
        #expect(out.contains("[REDACTED_MAC]"))
        #expect(out.contains("/Users/[REDACTED]/Downloads/image.img"))
    }

    @Test func enforces4000CharacterSummaryLimit() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let hugeBootargs = String(repeating: "a", count: 800)
        let noisyUBoot = sampleUBootV2 + "\n[extra]\n" + (0..<40).map { "line\($0)=" + String(repeating: "x", count: 120) }.joined(separator: "\n") + "\nbootargs=\(hugeBootargs)\n"
        try Data(noisyUBoot.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        let noisyDmesg = "== dmesg\n" + (0..<60).map { "[   10.\(String(format: "%03d", $0))] panel-generic-dsi warning \($0) " + String(repeating: "z", count: 140) }.joined(separator: "\n")
        try Data(noisyDmesg.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.summary.count <= CardBootLogs.maxSummaryLength)
        #expect(report.summary.hasPrefix(CardBootLogs.summaryHeader))
        #expect(report.summary.hasSuffix(CardBootLogs.summaryFooter))
    }

    // MARK: - Diagnostic Options, Clear Logs & Stock Write Refusal

    @Test func togglesDiagnosticFlagsAndClearsOnlyOldLogsOnGizletBoot() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let fm = FileManager.default

        // Place both clearable logs and protected OS boot files
        for name in ["uboot.log", "gizlet.log", "gizlet-late.log", "emmc-0.dtb", "emmc-boot.txt"] {
            try Data("log".utf8).write(to: vol.mountPoint.appendingPathComponent(name))
        }
        for keep in ["Image", "boot.scr", "g80c.dtb", "features", "setup.ini"] {
            try Data("os".utf8).write(to: vol.mountPoint.appendingPathComponent(keep))
        }

        // Toggle diag-safe
        try CardBootLogs.setDiagSafe(true, on: vol)
        #expect(CardBootLogs.readDiagnosticOptions(volume: vol).diagSafe)
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("diag-safe").path))

        // Set force-g80c then replace with force-r36s-v20
        try CardBootLogs.setForceBoard(.g80c, on: vol)
        #expect(CardBootLogs.readDiagnosticOptions(volume: vol).forceBoard == .g80c)
        try CardBootLogs.setForceBoard(.r36sV20, on: vol)
        #expect(CardBootLogs.readDiagnosticOptions(volume: vol).forceBoard == .r36sV20)
        #expect(!fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("force-g80c").path))
        #expect(CardBootLogs.inspect(volumes: [vol]).summary.contains("overrides=diag-safe,force-r36s-v20"))

        // Clear old logs: deletes only log/emmc dump files, keeps OS files and active flags
        let removed = try CardBootLogs.clearOldLogs(on: vol)
        #expect(Set(removed) == ["uboot.log", "gizlet.log", "gizlet-late.log", "emmc-0.dtb", "emmc-boot.txt"])
        for keep in ["Image", "boot.scr", "g80c.dtb", "features", "setup.ini", "diag-safe", "force-r36s-v20"] {
            #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent(keep).path))
        }

        // Turn off diag-safe & force board
        try CardBootLogs.setDiagSafe(false, on: vol)
        try CardBootLogs.setForceBoard(nil, on: vol)
        #expect(CardBootLogs.readDiagnosticOptions(volume: vol) == DiagnosticOptions())
    }

    @Test func refusesAnyWriteOrDeleteOnStockCardVolumes() throws {
        let stockVol = try makeVolumeDir("BOOT")
        let dtbPath = stockVol.mountPoint.appendingPathComponent("rk3326-r36s-linux.dtb")
        try makeSampleG80CDTB().write(to: dtbPath)

        #expect(throws: BootLogsError.readOnlyVolume("BOOT")) {
            try CardBootLogs.setDiagSafe(true, on: stockVol)
        }
        #expect(throws: BootLogsError.readOnlyVolume("BOOT")) {
            try CardBootLogs.setForceBoard(.g80c, on: stockVol)
        }
        #expect(throws: BootLogsError.readOnlyVolume("BOOT")) {
            try CardBootLogs.clearOldLogs(on: stockVol)
        }

        // Verify zero files created or deleted on stock card
        let remaining = try FileManager.default.contentsOfDirectory(atPath: stockVol.mountPoint.path)
        #expect(remaining == ["rk3326-r36s-linux.dtb"])
    }

    // MARK: - Symlink Traversal Protection

    @Test func ignoresAndRefusesSymlinksPointingOutsideVolume() throws {
        let outside = try temporaryDirectory("outside")
        let secretFile = outside.appendingPathComponent("secret.txt")
        try Data("TOP_SECRET_OUTSIDE_DATA".utf8).write(to: secretFile)
        let victimFile = outside.appendingPathComponent("victim.txt")
        try Data("DO_NOT_TOUCH".utf8).write(to: victimFile)

        // Gizlet volume with symlinked uboot.log and symlinked diag-safe
        let vol = try makeVolumeDir("GIZLETBOOT")
        let fm = FileManager.default
        try fm.createSymbolicLink(at: vol.mountPoint.appendingPathComponent("uboot.log"), withDestinationURL: secretFile)
        try fm.createSymbolicLink(at: vol.mountPoint.appendingPathComponent("diag-safe"), withDestinationURL: victimFile)

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.files.isEmpty)
        #expect(!report.summary.contains("TOP_SECRET_OUTSIDE_DATA"))

        // Refuses writing or deleting through symlinked diag-safe
        #expect(throws: BootLogsError.unsafePath("diag-safe")) {
            try CardBootLogs.setDiagSafe(true, on: vol)
        }
        #expect(throws: BootLogsError.unsafePath("diag-safe")) {
            try CardBootLogs.setDiagSafe(false, on: vol)
        }
        #expect(try String(contentsOf: victimFile, encoding: .utf8) == "DO_NOT_TOUCH")

        // Stock volume with symlinked dtb directory
        let outsideDTBDir = outside.appendingPathComponent("real-dtbs", isDirectory: true)
        try fm.createDirectory(at: outsideDTBDir, withIntermediateDirectories: true)
        try makeSampleG80CDTB().write(to: outsideDTBDir.appendingPathComponent("escaped.dtb"))

        let stockVol = try makeVolumeDir("BOOT")
        try fm.createSymbolicLink(at: stockVol.mountPoint.appendingPathComponent("dtb"), withDestinationURL: outsideDTBDir)
        let stockReport = CardBootLogs.inspect(volumes: [stockVol])
        #expect(stockReport.files.isEmpty)
        #expect(stockReport.inspectedDTBs.isEmpty)
    }

    // MARK: - .zip Bundle Export

    @Test func exportsRedactedZipBundleVerifiedByZipArchiveAndUnzip() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let dtbBytes = makeSampleG80CDTB()
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try dtbBytes.write(to: vol.mountPoint.appendingPathComponent("emmc-0.dtb"))
        try Data(sampleGizletLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        try Data(sampleGizletLateLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-late.log"))

        let report = CardBootLogs.inspect(volumes: [vol], clientInfo: "Gizlet macOS 0.6.0")
        let outDir = try temporaryDirectory("zip-out")
        let zipURL = outDir.appendingPathComponent("gizlet-boot-logs.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)

        // Verify with GizletCore's strict ZipArchive reader
        let archive = try ZipArchive(url: zipURL)
        let names = Set(archive.entries.map(\.name))
        #expect(names == ["summary.txt", "uboot.log", "emmc-0.dtb", "gizlet.log", "gizlet-late.log"])

        // Summary matches
        let summaryEntry = try #require(archive.entry(named: "summary.txt"))
        let summaryText = String(decoding: try archive.read(summaryEntry, limit: 1 << 20), as: UTF8.self)
        #expect(summaryText.contains(CardBootLogs.summaryHeader))
        #expect(summaryText.contains(CardBootLogs.summaryFooter))

        // DTB matches byte-for-byte
        let dtbEntry = try #require(archive.entry(named: "emmc-0.dtb"))
        #expect(try archive.read(dtbEntry, limit: 2 << 20) == dtbBytes)

        // Exported Linux logs are redacted
        let lateEntry = try #require(archive.entry(named: "gizlet-late.log"))
        let lateText = String(decoding: try archive.read(lateEntry, limit: 2 << 20), as: UTF8.self)
        #expect(!lateText.contains("192.168.1.42"))
        #expect(!lateText.contains("aa:bb:cc:dd:ee:ff"))
        #expect(!lateText.contains("fe80::1a2b"))
        #expect(!lateText.contains("MyWifiPassword"))
        #expect(!lateText.contains("MySecretSSID"))
        #expect(!lateText.contains("RootSecret123"))

        // Verify with system /usr/bin/unzip -t
        try runTool("/usr/bin/unzip", ["-t", zipURL.path])
    }

    @Test func exportsStockCardZipAndRejectsPostInspectSymlinkSwap() throws {
        let stockVol = try makeVolumeDir("BOOT")
        let dtbSub = stockVol.mountPoint.appendingPathComponent("dtb", isDirectory: true)
        try FileManager.default.createDirectory(at: dtbSub, withIntermediateDirectories: true)
        let dtbBytes = makeSampleG80CDTB()
        try dtbBytes.write(to: stockVol.mountPoint.appendingPathComponent("rk3326-r36s-linux.dtb"))
        try dtbBytes.write(to: dtbSub.appendingPathComponent("panel.dtb"))
        try Data("load mmc 1:1 ${dtb_loadaddr} rk3326-r36s-linux.dtb # /Users/alice/test\n".utf8)
            .write(to: stockVol.mountPoint.appendingPathComponent("boot.ini"))

        let report = CardBootLogs.inspect(volumes: [stockVol])
        let outDir = try temporaryDirectory("stock-zip")
        let zipURL = outDir.appendingPathComponent("stock-card.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)

        let archive = try ZipArchive(url: zipURL)
        #expect(Set(archive.entries.map(\.name)) == ["summary.txt", "rk3326-r36s-linux.dtb", "dtb/panel.dtb", "boot.ini"])
        let bootIni = String(decoding: try archive.read(try #require(archive.entry(named: "boot.ini")), limit: 1 << 20), as: UTF8.self)
        #expect(!bootIni.contains("alice"))
        try runTool("/usr/bin/unzip", ["-t", zipURL.path])

        // Post-inspect TOCTOU symlink swap: replace boot.ini with symlink outside volume and verify export refuses it
        let outside = try temporaryDirectory("toctou")
        let secret = outside.appendingPathComponent("secret.txt")
        try Data("ESCAPED_SECRET".utf8).write(to: secret)
        let bootIniURL = stockVol.mountPoint.appendingPathComponent("boot.ini")
        try FileManager.default.removeItem(at: bootIniURL)
        try FileManager.default.createSymbolicLink(at: bootIniURL, withDestinationURL: secret)

        let badZipURL = outDir.appendingPathComponent("should-fail.zip")
        #expect(throws: BootLogsError.unsafePath("boot.ini")) {
            try CardBootLogs.exportZip(report: report, to: badZipURL)
        }
        #expect(!FileManager.default.fileExists(atPath: badZipURL.path))
    }

    @Test func handlesOversizedTextLogAndLegacyGizletLogCleanly() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let legacyGizlet = """
        == Gizlet OS boot log
        Linux gizlet 7.1.2 #1 SMP aarch64 GNU/Linux
        == Gizlet OS services
        gizlet-session.service loaded failed failed Gizlet Session
        data mounts unavailable
        == display and input
        /sys/class/drm/card0-DSI-1/status: connected
        /sys/class/backlight/backlight/brightness: 128
        == dmesg
        [    0.000000] Machine model: Game Console R36S V20
        [    1.500000] panel-generic-dsi ff450000.dsi.0: display ID 30 52 01
        """ + "\n" + String(repeating: "x", count: CardBootLogs.maxFileBytes + 4096)
        try Data(legacyGizlet.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.stage == .stage2LinuxBooted)
        #expect(report.linux?.machineModel == "Game Console R36S V20")
        #expect(report.linux?.failedUnits == ["gizlet-session.service"])
        #expect(report.linux?.dataMountsStatus == "data mounts unavailable")
        #expect(report.summary.count <= CardBootLogs.maxSummaryLength)

        let outDir = try temporaryDirectory("oversized-zip")
        let zipURL = outDir.appendingPathComponent("capped.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)
        let archive = try ZipArchive(url: zipURL)
        let entry = try #require(archive.entry(named: "gizlet.log"))
        #expect(entry.size <= UInt64(CardBootLogs.maxFileBytes))
    }

    @Test func redactsSensitiveEnvVarsInExportedUBootLogZip() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let legacyEnvExport = """
        bootargs=console=ttyS2,1500000n8 vt.global_cursor_default=0 root=/dev/mmcblk1p2 ro
        dtb_name=rk3326-anbernic-rg351v.dtb
        ethaddr=aa:bb:cc:dd:ee:ff
        ipaddr=192.168.1.50
        serverip=10.0.0.2
        boot_password=MyUBootSecret
        auth_token=tok_secret_999
        wifi_psk=SuperKey42
        ssid=HomeNet5G
        local_dump=/Users/alice/uboot.bin
        gizlet_diag=adc0=509 adc2=1020 emmc_rc=init:-95 emmc_mb=0 lcd_rst=FL
        gizlet_dtb=g80c.dtb
        gizlet_emmc=no
        gizlet_lcd_rst=d3
        gizlet_selection=g80c
        gizlet_stage=booti
        hwrev=rg351v
        """
        var raw = Data(legacyEnvExport.utf8)
        raw.append(contentsOf: [0, 0])
        try raw.write(to: vol.mountPoint.appendingPathComponent("uboot.log"))

        let report = CardBootLogs.inspect(volumes: [vol], clientInfo: "Gizlet macOS 0.6.0")
        let outDir = try temporaryDirectory("uboot-redact-zip")
        let zipURL = outDir.appendingPathComponent("uboot-redacted.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)

        let archive = try ZipArchive(url: zipURL)
        let ubootEntry = try #require(archive.entry(named: "uboot.log"))
        let exportedUBoot = String(decoding: try archive.read(ubootEntry, limit: 1 << 20), as: UTF8.self)

        for leaked in ["aa:bb:cc:dd:ee:ff", "192.168.1.50", "10.0.0.2", "MyUBootSecret", "tok_secret_999", "SuperKey42", "HomeNet5G", "alice"] {
            #expect(!exportedUBoot.contains(leaked), "leaked \(leaked) in exported uboot.log:\n\(exportedUBoot)")
            #expect(!report.summary.contains(leaked), "leaked \(leaked) in summary:\n\(report.summary)")
        }
        #expect(exportedUBoot.contains("hwrev=rg351v"))
        #expect(exportedUBoot.contains("gizlet_selection=g80c"))
        #expect(exportedUBoot.contains("ethaddr=[REDACTED_MAC]"))
        #expect(exportedUBoot.contains("ipaddr=[REDACTED_IP]"))
        #expect(exportedUBoot.contains("boot_password=[REDACTED]"))
        #expect(exportedUBoot.contains("auth_token=[REDACTED]"))
        #expect(exportedUBoot.contains("wifi_psk=[REDACTED]"))
        try runTool("/usr/bin/unzip", ["-t", zipURL.path])
    }

    @Test func allowsReadOnlyInspectionOnWriteProtectedCardWhileRefusingWrites() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))

        let writeProtectedCard = DiskInfo(
            bsdName: "disk9", mediaName: "SD Card", vendor: "SanDisk", model: "Ultra",
            size: 32 << 30, blockSize: 512, isRemovable: true, isEjectable: true,
            isInternal: false, isWritable: false, protocolName: "Secure Digital",
            isVirtual: false, isSynthesized: false, appearanceTime: 1,
            volumes: [VolumeInfo(bsdName: "disk9s1", name: "GIZLETBOOT", kind: "msdos", mountPoint: vol.mountPoint)]
        )

        // Write validation must still reject write-protected cards; read-only Boot Logs inspection allows them.
        #expect(diskProblem(writeProtectedCard, protected: ["disk0"]) == "write-protected")
        #expect(CardBootLogs.inspectProblem(writeProtectedCard, protected: ["disk0"]) == nil)

        // Protected, internal, synthesized APFS, and virtual disks remain forbidden even for inspection.
        #expect(CardBootLogs.inspectProblem(writeProtectedCard, protected: ["disk9"]) != nil)
        var internalDisk = writeProtectedCard
        internalDisk.isInternal = true
        internalDisk.isRemovable = false
        #expect(CardBootLogs.inspectProblem(internalDisk, protected: ["disk0"]) != nil)
        var apfsDisk = writeProtectedCard
        apfsDisk.isSynthesized = true
        #expect(CardBootLogs.inspectProblem(apfsDisk, protected: ["disk0"]) != nil)
        var virtualDisk = writeProtectedCard
        virtualDisk.isVirtual = true
        #expect(CardBootLogs.inspectProblem(virtualDisk, protected: ["disk0"]) != nil)
        #expect(CardBootLogs.inspectProblem(virtualDisk, protected: ["disk0"], allowDiskImages: true) == nil)

        // Read-only inspection works and produces the full report, while diagnostic writes are refused.
        let report = CardBootLogs.inspect(disk: writeProtectedCard, appVersion: "0.6.0")
        #expect(report.isGizletCard)
        #expect(report.stage == .stage1UBootOnly)
        let primary = try #require(report.primaryVolume)
        #expect(!primary.isWritable)

        #expect(throws: BootLogsError.readOnlyVolume("GIZLETBOOT")) {
            try CardBootLogs.setDiagSafe(true, on: primary)
        }
        #expect(throws: BootLogsError.readOnlyVolume("GIZLETBOOT")) {
            try CardBootLogs.setForceBoard(.g80c, on: primary)
        }
        #expect(throws: BootLogsError.readOnlyVolume("GIZLETBOOT")) {
            try CardBootLogs.clearOldLogs(on: primary)
        }
        #expect(FileManager.default.fileExists(atPath: vol.mountPoint.appendingPathComponent("uboot.log").path))
        #expect(!FileManager.default.fileExists(atPath: vol.mountPoint.appendingPathComponent("diag-safe").path))
    }

    @Test func redactsMultiwordUnquotedCredentialsInProcessListingsAndLogs() throws {
        let processLog = """
        == processes
        123 S 00:01 iwctl --passphrase Correct Horse Battery Staple station wlan0 connect My Home Network
        124 S 00:01 iwctl station wlan0 connect Coffee Shop Guest 5G
        125 S 00:01 /usr/bin/gizlet-ssh ssh-password My Multi Word SSH Pass --port 22
        126 S 00:01 wpa_passphrase Family WiFi Network Another Multiword Secret
        127 S 00:01 /usr/bin/helper --password Alpha Beta Gamma
        == config
        Passphrase=Four Words With Spaces
        psk=Wifi Key With Spaces
        boot_password=Two Words Secret
        SSID: Living Room 5G
        """

        let redacted = BootLogRedactor.redact(processLog)
        for leaked in [
            "Correct", "Horse", "Battery", "Staple",
            "My Home Network", "Home", "Network",
            "Coffee", "Shop", "Guest",
            "Multi", "Word", "SSH Pass",
            "Family", "Another", "Multiword",
            "Alpha", "Beta", "Gamma",
            "Four", "Words", "Spaces",
            "Wifi Key", "Two", "Living", "Room",
        ] {
            #expect(!redacted.contains(leaked), "leaked \(leaked) in:\n\(redacted)")
        }

        // Also verify end-to-end inside an exported gizlet-late.log in a .zip bundle
        let vol = try makeVolumeDir("GIZLETBOOT")
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try Data(sampleGizletLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        try Data(processLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-late.log"))

        let report = CardBootLogs.inspect(volumes: [vol])
        let outDir = try temporaryDirectory("multiword-zip")
        let zipURL = outDir.appendingPathComponent("multiword-redacted.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)

        let archive = try ZipArchive(url: zipURL)
        let lateText = String(decoding: try archive.read(try #require(archive.entry(named: "gizlet-late.log")), limit: 1 << 20), as: UTF8.self)
        for leaked in ["Correct", "Horse", "Battery", "Staple", "Home", "Network", "Coffee", "Multi", "Alpha", "Four", "Living"] {
            #expect(!lateText.contains(leaked), "leaked \(leaked) in exported zip:\n\(lateText)")
        }
    }

    @Test func bindsMutationsToValidatedFilesystemAndRejectsMismatchedDeviceOrIdentity() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let fm = FileManager.default
        try Data("u".utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try Data("g".utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        try Data("f".utf8).write(to: vol.mountPoint.appendingPathComponent("force-g80c"))

        // Mismatched expected partition BSD device must be rejected via fstatfs(dirfd) without touching any file.
        let wrongDeviceVol = BootLogVolume(
            name: "GIZLETBOOT",
            kind: "msdos",
            mountPoint: vol.mountPoint,
            isWritable: true,
            partitionBSDName: "disk99s1",
            diskIdentity: nil
        )
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.setDiagSafe(true, on: wrongDeviceVol)
        }
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.setForceBoard(.r36sV20, on: wrongDeviceVol)
        }
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.clearOldLogs(on: wrongDeviceVol)
        }
        #expect(!fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("diag-safe").path))
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("force-g80c").path))
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("uboot.log").path))

        // Failed live identity check after opening dirfd must also reject without modifying files.
        let fakeIdentity = DiskIdentity(bsdName: "disk99", appearanceTime: 12345, size: 32 << 30, mediaName: "Swapped")
        let swappedVol = BootLogVolume(
            name: "GIZLETBOOT",
            kind: "msdos",
            mountPoint: vol.mountPoint,
            isWritable: true,
            partitionBSDName: nil,
            diskIdentity: fakeIdentity
        )
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.setDiagSafe(true, on: swappedVol)
        }
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.clearOldLogs(on: vol, verifyIdentity: { false })
        }
        #expect(!fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("diag-safe").path))
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("uboot.log").path))

        // Validated single-dirfd path succeeds when identity check passes (checking verifyIdentity invoked once per mutation).
        var checks = 0
        try CardBootLogs.setDiagSafe(true, on: vol, verifyIdentity: { checks += 1; return true })
        try CardBootLogs.setForceBoard(.r36sV20, on: vol, verifyIdentity: { checks += 1; return true })
        let removed = try CardBootLogs.clearOldLogs(on: vol, verifyIdentity: { checks += 1; return true })
        #expect(checks == 3)
        #expect(Set(removed) == ["uboot.log", "gizlet.log"])
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("diag-safe").path))
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("force-r36s-v20").path))
        #expect(!fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("force-g80c").path))
    }
}
