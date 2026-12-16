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
        #expect(report.files.map(\.displayName) == ["uboot.log", "emmc-boot.txt", "emmc-0.dtb"])
        #expect(report.files[0].isOpenable)
        #expect(report.files[1].isOpenable)
        #expect(!report.files[2].isOpenable)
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
        // Secrets in dmesg must be redacted in summary while private LAN IPv4 is preserved
        #expect(report.summary.contains("192.168.1.42"))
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
        inet 192.168.1.42/24 brd 10.0.0.255 gw 172.16.0.1 ll 169.254.1.2 dns 127.0.0.53 lan 100.64.0.1 bind 0.0.0.0:22
        public 203.0.113.5/32 dns2 8.8.8.8 out 172.32.0.1 cgnat_out 100.128.0.1
        inet6 fe80::1a2b:3c4d:5e6f:7890%wlan0/64 and 2001:db8::1 and ::1
        link/ether aa:bb:cc:dd:ee:ff and 00-11-22-33-44-55
        iwctl --passphrase "Top Secret!" station wlan0 connect HomeWiFi5G
        --passphrase=OtherPass ssh-password MyRootPass psk=WifiKey99
        SSID: MyLivingRoom ssid="Guest Net" Connected network: OfficeCorp
                    Connected network     My Home Mesh 5G
        path=/Users/alice/Downloads/image.img win=C:\\Users\\bob\\Desktop\\log.txt
        """

        let out = BootLogRedactor.redact(input)

        // Preserved hardware / version signals and private/local IPv4 ranges
        #expect(out.contains("v0.5.12"))
        #expect(out.contains("kernel=7.1.2"))
        #expect(out.contains("cid=15:AJTD4R:07"))
        #expect(out.contains("usb=0bda:8179"))
        #expect(out.contains("p1:fat:128M,p2:ext4:3200M"))
        #expect(out.contains("H:150,40,135 V:20,6,12"))
        #expect(out.contains("foo::bar"))
        #expect(out.contains("[    1.842]"))
        #expect(out.contains("ff450000.dsi.0"))
        #expect(out.contains("192.168.1.42/24"))
        #expect(out.contains("10.0.0.255"))
        #expect(out.contains("172.16.0.1"))
        #expect(out.contains("169.254.1.2"))
        #expect(out.contains("127.0.0.53"))
        #expect(out.contains("100.64.0.1"))
        #expect(out.contains("0.0.0.0:22"))
        #expect(out.contains(#"C:\Users\[REDACTED]\Desktop\log.txt"#))

        // Redacted secrets and public IPs
        for leaked in [
            "203.0.113.5", "8.8.8.8", "172.32.0.1", "100.128.0.1",
            "fe80::1a2b", "2001:db8::1", "::1",
            "aa:bb:cc:dd:ee:ff", "00-11-22-33-44-55",
            "Top Secret!", "OtherPass", "MyRootPass", "WifiKey99",
            "HomeWiFi5G", "MyLivingRoom", "Guest Net", "OfficeCorp", "My Home Mesh 5G",
            "alice", "bob",
        ] {
            #expect(!out.contains(leaked), "leaked \(leaked) in:\n\(out)")
        }
        #expect(out.contains("[REDACTED_IP]"))
        #expect(out.contains("[REDACTED_IPV6]"))
        #expect(out.contains("[REDACTED_MAC]"))
        #expect(out.contains("Connected network     [REDACTED]"))
        #expect(out.contains("/Users/[REDACTED]/Downloads/image.img"))
        #expect(BootLogRedactor.redact(out) == out)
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

        // Place both clearable logs and protected OS boot files (including dtbs/)
        for name in ["uboot.log", "gizlet.log", "gizlet-late.log", "emmc-0.dtb", "emmc-boot.txt"] {
            try Data("log".utf8).write(to: vol.mountPoint.appendingPathComponent(name))
        }
        for keep in ["Image", "boot.scr", "features", "setup.ini"] {
            try Data("os".utf8).write(to: vol.mountPoint.appendingPathComponent(keep))
        }
        let dtbsDir = vol.mountPoint.appendingPathComponent("dtbs", isDirectory: true)
        try fm.createDirectory(at: dtbsDir, withIntermediateDirectories: true)
        try Data("auto\n".utf8).write(to: dtbsDir.appendingPathComponent("selection.txt"))
        try Data("dtb".utf8).write(to: dtbsDir.appendingPathComponent("g80c.dtb"))
        try Data("dtb".utf8).write(to: dtbsDir.appendingPathComponent("r36s-v20.dtb"))

        // Write freq.txt + legacy flag and inspect overrides
        try Data("cpu_min=816\ncpu_max=1296\ngpu_min=200\ngpu_max=560\n".utf8).write(to: vol.mountPoint.appendingPathComponent("freq.txt"))
        try Data().write(to: vol.mountPoint.appendingPathComponent("overclock-cpu"))
        let opts = CardBootLogs.readDiagnosticOptions(volume: vol)
        #expect(opts.hasCustomFreq)
        #expect(opts.freqSummary == "cpu=816-1296, gpu=200-560")
        #expect(opts.activeOverrides == ["freq.txt(cpu=816-1296,gpu=200-560)", "overclock-cpu"])

        // Set dtbs/selection.txt to g80c.dtb then replace with r36s-v20.dtb
        try CardBootLogs.setBoardSelection(.dtb("g80c.dtb"), on: vol)
        #expect(CardBootLogs.readDiagnosticOptions(volume: vol).boardSelection == "g80c.dtb")
        try CardBootLogs.setBoardSelection(.dtb("r36s-v20.dtb"), on: vol)
        #expect(CardBootLogs.readDiagnosticOptions(volume: vol).boardSelection == "r36s-v20.dtb")
        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(!report.files.contains(where: { $0.displayName.caseInsensitiveCompare("freq.txt") == .orderedSame }))
        let summary = report.summary
        #expect(summary.contains("overrides=freq.txt(cpu=816-1296,gpu=200-560),overclock-cpu"))
        #expect(summary.contains("board_selection=r36s-v20.dtb"))

        // Clear old logs: deletes only log/emmc dump files, keeps OS files, dtbs/, and freq.txt
        let removed = try CardBootLogs.clearOldLogs(on: vol)
        #expect(Set(removed) == ["uboot.log", "gizlet.log", "gizlet-late.log", "emmc-0.dtb", "emmc-boot.txt"])
        for keep in ["Image", "boot.scr", "features", "setup.ini", "freq.txt", "overclock-cpu", "dtbs/selection.txt", "dtbs/g80c.dtb"] {
            #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent(keep).path))
        }

        // Restore default clocks removes freq.txt + legacy flags & reset selection to auto
        let resetRemoved = try CardBootLogs.resetFreqConfig(on: vol)
        #expect(Set(resetRemoved) == ["freq.txt", "overclock-cpu"])
        #expect(try CardBootLogs.resetFreqConfig(on: vol).isEmpty)
        try CardBootLogs.setBoardSelection(.auto, on: vol)
        #expect(CardBootLogs.readDiagnosticOptions(volume: vol) == DiagnosticOptions(activeOverrides: [], freqSummary: nil, boardSelection: "auto"))
    }

    @Test func parsesFreqTxtEdgeCases() {
        #expect(CardBootLogs.parseFreqSummary("\u{feff}# comment\r\nCPU_MIN = 816\r\ncpu_max = 1296\r\n") == "cpu=816-1296")
        #expect(CardBootLogs.parseFreqSummary("cpu_min=1008\ncpu_max=1008\ngpu_min=480\ngpu_max=480\n") == "cpu=1008-1008, gpu=480-480")
        // Inverted range and invalidated duplicate key are ignored
        #expect(CardBootLogs.parseFreqSummary("cpu_min=1296\ncpu_max=816\ngpu_min=200\ngpu_max=480\ngpu_max=bad\n") == nil)
        #expect(CardBootLogs.parseFreqSummary("# empty\n") == nil)
    }

    @Test func refusesAnyWriteOrDeleteOnStockCardVolumes() throws {
        let stockVol = try makeVolumeDir("BOOT")
        let dtbPath = stockVol.mountPoint.appendingPathComponent("rk3326-r36s-linux.dtb")
        try makeSampleG80CDTB().write(to: dtbPath)

        #expect(throws: BootLogsError.readOnlyVolume("BOOT")) {
            try CardBootLogs.resetFreqConfig(on: stockVol)
        }
        #expect(throws: BootLogsError.readOnlyVolume("BOOT")) {
            try CardBootLogs.setBoardSelection(.dtb("g80c.dtb"), on: stockVol)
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

        // Gizlet volume with symlinked uboot.log and symlinked freq.txt
        let vol = try makeVolumeDir("GIZLETBOOT")
        let fm = FileManager.default
        try fm.createSymbolicLink(at: vol.mountPoint.appendingPathComponent("uboot.log"), withDestinationURL: secretFile)
        try fm.createSymbolicLink(at: vol.mountPoint.appendingPathComponent("freq.txt"), withDestinationURL: victimFile)

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.files.isEmpty)
        #expect(!report.summary.contains("TOP_SECRET_OUTSIDE_DATA"))

        // Refuses deleting through symlinked freq.txt
        #expect(throws: BootLogsError.unsafePath("freq.txt")) {
            try CardBootLogs.resetFreqConfig(on: vol)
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

        // Exported Linux logs keep private LAN IPv4 while redacting MACs, IPv6, and secrets
        let lateEntry = try #require(archive.entry(named: "gizlet-late.log"))
        let lateText = String(decoding: try archive.read(lateEntry, limit: 2 << 20), as: UTF8.self)
        #expect(lateText.contains("192.168.1.42/24"))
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
        serverip=203.0.113.2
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

        for leaked in ["aa:bb:cc:dd:ee:ff", "203.0.113.2", "MyUBootSecret", "tok_secret_999", "SuperKey42", "HomeNet5G", "alice"] {
            #expect(!exportedUBoot.contains(leaked), "leaked \(leaked) in exported uboot.log:\n\(exportedUBoot)")
            #expect(!report.summary.contains(leaked), "leaked \(leaked) in summary:\n\(report.summary)")
        }
        #expect(exportedUBoot.contains("hwrev=rg351v"))
        #expect(exportedUBoot.contains("gizlet_selection=g80c"))
        #expect(exportedUBoot.contains("ethaddr=[REDACTED_MAC]"))
        #expect(exportedUBoot.contains("ipaddr=192.168.1.50"))
        #expect(exportedUBoot.contains("serverip=[REDACTED_IP]"))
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
            try CardBootLogs.resetFreqConfig(on: primary)
        }
        #expect(throws: BootLogsError.readOnlyVolume("GIZLETBOOT")) {
            try CardBootLogs.setBoardSelection(.dtb("g80c.dtb"), on: primary)
        }
        #expect(throws: BootLogsError.readOnlyVolume("GIZLETBOOT")) {
            try CardBootLogs.clearOldLogs(on: primary)
        }
        #expect(FileManager.default.fileExists(atPath: vol.mountPoint.appendingPathComponent("uboot.log").path))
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
        try Data("cpu_min=600\ncpu_max=1416\n".utf8).write(to: vol.mountPoint.appendingPathComponent("freq.txt"))
        let dtbsDir = vol.mountPoint.appendingPathComponent("dtbs", isDirectory: true)
        try fm.createDirectory(at: dtbsDir, withIntermediateDirectories: true)
        try Data("g80c.dtb\n".utf8).write(to: dtbsDir.appendingPathComponent("selection.txt"))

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
            try CardBootLogs.resetFreqConfig(on: wrongDeviceVol)
        }
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.setBoardSelection(.dtb("r36s-v20.dtb"), on: wrongDeviceVol)
        }
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.clearOldLogs(on: wrongDeviceVol)
        }
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("freq.txt").path))
        #expect(try String(contentsOf: dtbsDir.appendingPathComponent("selection.txt"), encoding: .utf8) == "g80c.dtb\n")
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
            try CardBootLogs.resetFreqConfig(on: swappedVol)
        }
        #expect(throws: BootLogsError.cardChanged("GIZLETBOOT")) {
            try CardBootLogs.clearOldLogs(on: vol, verifyIdentity: { false })
        }
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("freq.txt").path))
        #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("uboot.log").path))

        // Validated single-dirfd path succeeds when identity check passes (checking verifyIdentity invoked once per mutation).
        var checks = 0
        let freqRemoved = try CardBootLogs.resetFreqConfig(on: vol, verifyIdentity: { checks += 1; return true })
        try CardBootLogs.setBoardSelection(.dtb("r36s-v20.dtb"), on: vol, verifyIdentity: { checks += 1; return true })
        let removed = try CardBootLogs.clearOldLogs(on: vol, verifyIdentity: { checks += 1; return true })
        #expect(checks == 3)
        #expect(freqRemoved == ["freq.txt"])
        #expect(Set(removed) == ["uboot.log", "gizlet.log"])
        #expect(!fm.fileExists(atPath: vol.mountPoint.appendingPathComponent("freq.txt").path))
        #expect(try String(contentsOf: dtbsDir.appendingPathComponent("selection.txt"), encoding: .utf8) == "r36s-v20.dtb\n")
    }

    // MARK: - Rule-Based Discovery, Exclusions, Budget, Tail Truncation & Late Merge

    @Test func discoversRulesAndDiagnosticsDirectoryWhileExcludingSensitiveAndBinaryFiles() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let fm = FileManager.default
        let diagDir = vol.mountPoint.appendingPathComponent("diagnostics", isDirectory: true)
        let nestedDir = diagDir.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: nestedDir, withIntermediateDirectories: true)

        // Included files across P0..P3
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try Data(sampleGizletLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        try Data(sampleGizletLateLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-late.log"))
        try Data("setenv bootargs console=ttyS2\n".utf8).write(to: vol.mountPoint.appendingPathComponent("emmc-boot.txt"))
        try makeSampleG80CDTB().write(to: vol.mountPoint.appendingPathComponent("emmc-0.dtb"))
        try makeSampleG80CDTB().write(to: vol.mountPoint.appendingPathComponent("emmc-4.dtb"))
        try Data("diag psk=DiagSecret99\ninet 10.9.8.7 wan 198.51.100.7\n".utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-diag.log"))
        try Data("notes ssid=MyRootSSID\n".utf8).write(to: vol.mountPoint.appendingPathComponent("extra-notes.txt"))
        try Data("wifi --passphrase SnapWifiPass mac=11:22:33:44:55:66\n".utf8).write(to: diagDir.appendingPathComponent("wifi.log"))
        try Data(#"{"passphrase": "Json\"WifiPass", "password": "prefix\"LeakedSecret99", "ssid": "Json\"HomeNet", "ip": "192.168.5.6", "channel": 6}"#.utf8)
            .write(to: diagDir.appendingPathComponent("audio.json"))
        try Data("k,v\nmac,aa:bb:cc:dd:ee:ff\n".utf8).write(to: diagDir.appendingPathComponent("metrics.csv"))
        try Data("user_path=/Users/alice/test\n".utf8).write(to: diagDir.appendingPathComponent("probe.ini"))

        // Excluded files in root and diagnostics/
        try Data("wifi_passphrase=NeverExportMe\nssh_password=NeverExportSSH\n".utf8)
            .write(to: vol.mountPoint.appendingPathComponent("setup.ini"))
        try Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFakeKey alice@host\n".utf8)
            .write(to: vol.mountPoint.appendingPathComponent("authorized_keys"))
        try Data("PRIVATE_KEY_DATA".utf8).write(to: vol.mountPoint.appendingPathComponent("secret.key"))
        try Data("PEM_CERT_DATA".utf8).write(to: vol.mountPoint.appendingPathComponent("cert.pem"))
        try Data("KERNEL_IMAGE".utf8).write(to: vol.mountPoint.appendingPathComponent("Image"))
        try Data("BOOT_SCR".utf8).write(to: vol.mountPoint.appendingPathComponent("boot.scr"))
        try makeSampleG80CDTB().write(to: vol.mountPoint.appendingPathComponent("r36s.dtb"))
        try Data("appledouble".utf8).write(to: vol.mountPoint.appendingPathComponent("._gizlet.log"))
        try Data("dsstore".utf8).write(to: vol.mountPoint.appendingPathComponent(".DS_Store"))
        try Data("card-inbox\n".utf8).write(to: vol.mountPoint.appendingPathComponent("features"))
        try Data("wifi_passphrase=NestedSetupSecret\n".utf8).write(to: diagDir.appendingPathComponent("setup.ini"))
        try Data("KEY_IN_DIAG".utf8).write(to: diagDir.appendingPathComponent("private.key"))
        try Data("DOT_IN_DIAG".utf8).write(to: diagDir.appendingPathComponent("._wifi.log"))
        try Data("DEEP_FILE".utf8).write(to: nestedDir.appendingPathComponent("sub.log"))
        try Data("BIN_IN_DIAG".utf8).write(to: diagDir.appendingPathComponent("dump.bin"))

        let report = CardBootLogs.inspect(volumes: [vol])
        let discovered = Set(report.files.map(\.displayName))

        #expect(discovered == [
            "uboot.log", "gizlet.log", "gizlet-late.log", "emmc-boot.txt",
            "emmc-0.dtb", "emmc-4.dtb",
            "gizlet-diag.log", "extra-notes.txt",
            "diagnostics/wifi.log", "diagnostics/audio.json", "diagnostics/metrics.csv", "diagnostics/probe.ini",
        ])
        #expect(report.files.first(where: { $0.displayName == "gizlet-diag.log" })?.kind == .otherLog)
        #expect(report.files.first(where: { $0.displayName == "diagnostics/wifi.log" })?.kind == .diagnosticSnapshot)

        // Priority ordering: P0 before P1 before P2 before P3
        let idxLate = try #require(report.files.firstIndex(where: { $0.displayName == "gizlet-late.log" }))
        let idxDtb = try #require(report.files.firstIndex(where: { $0.displayName == "emmc-0.dtb" }))
        let idxOther = try #require(report.files.firstIndex(where: { $0.displayName == "gizlet-diag.log" }))
        let idxDiag = try #require(report.files.firstIndex(where: { $0.displayName == "diagnostics/wifi.log" }))
        #expect(idxLate < idxDtb && idxDtb < idxOther && idxOther < idxDiag)

        // Export and verify all newly included text files are redacted and excluded files never enter .zip
        let outDir = try temporaryDirectory("rule-bundle-zip")
        let zipURL = outDir.appendingPathComponent("rules.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)
        let archive = try ZipArchive(url: zipURL)
        let zipNames = Set(archive.entries.map(\.name))

        for banned in ["setup.ini", "authorized_keys", "secret.key", "cert.pem", "Image", "boot.scr", "r36s.dtb",
                       "._gizlet.log", ".DS_Store", "features", "diagnostics/setup.ini", "diagnostics/private.key",
                       "diagnostics/._wifi.log", "diagnostics/nested/sub.log", "diagnostics/dump.bin"] {
            #expect(!zipNames.contains(banned), "excluded file \(banned) entered zip")
        }

        let diagText = String(decoding: try archive.read(try #require(archive.entry(named: "gizlet-diag.log")), limit: 1 << 20), as: UTF8.self)
        #expect(!diagText.contains("DiagSecret99"))
        #expect(diagText.contains("10.9.8.7"))
        #expect(!diagText.contains("198.51.100.7"))

        let wifiText = String(decoding: try archive.read(try #require(archive.entry(named: "diagnostics/wifi.log")), limit: 1 << 20), as: UTF8.self)
        #expect(!wifiText.contains("SnapWifiPass"))
        #expect(!wifiText.contains("11:22:33:44:55:66"))

        let jsonText = String(decoding: try archive.read(try #require(archive.entry(named: "diagnostics/audio.json")), limit: 1 << 20), as: UTF8.self)
        #expect(!jsonText.contains("Json"))
        #expect(!jsonText.contains("WifiPass"))
        #expect(!jsonText.contains("LeakedSecret99"))
        #expect(!jsonText.contains("HomeNet"))
        #expect(jsonText.contains("192.168.5.6"))
        #expect(jsonText.contains(#""channel": 6"#))

        let probeText = String(decoding: try archive.read(try #require(archive.entry(named: "diagnostics/probe.ini")), limit: 1 << 20), as: UTF8.self)
        #expect(!probeText.contains("alice"))
        try runTool("/usr/bin/unzip", ["-t", zipURL.path])
    }

    @Test func capsDiagnosticsDirectoryTo32NewestFiles() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let diagDir = vol.mountPoint.appendingPathComponent("diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 0..<40 {
            let fileURL = diagDir.appendingPathComponent(String(format: "snap-%02d.log", i))
            try Data("snap \(i)\n".utf8).write(to: fileURL)
            try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(Double(i * 60))], ofItemAtPath: fileURL.path)
        }

        let report = CardBootLogs.inspect(volumes: [vol])
        let diagFiles = report.files.filter { $0.kind == .diagnosticSnapshot }
        #expect(diagFiles.count == CardBootLogs.maxDiagnosticsFiles)
        #expect(diagFiles.first?.displayName == "diagnostics/snap-39.log")
        #expect(diagFiles.last?.displayName == "diagnostics/snap-08.log")
    }

    @Test func tailTruncatesOversizedTextSafelyAndEnforces10MiBTotalBundleBudget() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let diagDir = vol.mountPoint.appendingPathComponent("diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)

        // Core P0 log (small)
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))

        // Oversized UTF-8 text file (> 2 MiB) with multi-byte characters and distinct head/tail markers
        let headMarker = "HEAD_SHOULD_BE_DROPPED\n"
        let tailMarker = "\nTAIL_MUST_SURVIVE_UTF8_中文\n"
        let fillerUnit = "质子WiFi日志行0123456789\n" // multi-byte UTF-8
        var oversized = headMarker
        while oversized.utf8.count < CardBootLogs.maxFileBytes + 8192 {
            oversized += fillerUnit
        }
        oversized += tailMarker
        try Data(oversized.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))

        // Six 1.9 MiB diagnostics snapshots -> combined payload exceeds 10 MiB total budget
        let chunk = Data(repeating: UInt8(ascii: "A"), count: 1_900_000)
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for i in 0..<6 {
            let url = diagDir.appendingPathComponent("bulk-\(i).log")
            try chunk.write(to: url)
            try FileManager.default.setAttributes([.modificationDate: base.addingTimeInterval(Double((10 - i) * 60))], ofItemAtPath: url.path)
        }

        let report = CardBootLogs.inspect(volumes: [vol])
        let outDir = try temporaryDirectory("budget-zip")
        let zipURL = outDir.appendingPathComponent("budget.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)

        let archive = try ZipArchive(url: zipURL)
        let totalUncompressed = archive.entries.reduce(UInt64(0)) { $0 + $1.size }
        #expect(totalUncompressed <= UInt64(CardBootLogs.maxBundleTotalBytes))

        // P0 files must be kept; gizlet.log must contain the tail marker and valid UTF-8
        #expect(archive.entry(named: "uboot.log") != nil)
        let gizletEntry = try #require(archive.entry(named: "gizlet.log"))
        #expect(gizletEntry.size <= UInt64(CardBootLogs.maxFileBytes))
        let gizletData = try archive.read(gizletEntry, limit: UInt64(CardBootLogs.maxFileBytes))
        let gizletStr = try #require(String(data: gizletData, encoding: .utf8))
        #expect(!gizletStr.contains("HEAD_SHOULD_BE_DROPPED"))
        #expect(gizletStr.contains("TAIL_MUST_SURVIVE_UTF8_中文"))

        // Lower-priority snapshots past 10 MiB must be skipped and recorded in summary.txt
        let summaryText = String(decoding: try archive.read(try #require(archive.entry(named: "summary.txt")), limit: 1 << 20), as: UTF8.self)
        #expect(summaryText.contains("bundle_skipped="))
        #expect(summaryText.contains("diagnostics/bulk-5.log"))
        #expect(archive.entry(named: "diagnostics/bulk-5.log") == nil)
        #expect(archive.entry(named: "diagnostics/bulk-0.log") != nil)
        try runTool("/usr/bin/unzip", ["-t", zipURL.path])
    }

    @Test func mergesLateLogDmesgUsbWifiPowerAndIwdErrorsIntoSummary() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let earlyLog = """
        == Gizlet OS diag summary
        os_version=Gizlet OS v0.6.4
        machine_model=Game Console R36S V30
        usb=none
        wifi=none(iwd:inactive)
        failed_units=none
        == dmesg
        [    0.000000] Machine model: Game Console R36S V30
        [    1.842100] panel-generic-dsi ff450000.dsi.0: display ID fe 52 02
        """
        let lateLog = """
        == Gizlet OS state 15 s after boot
        == usb devices
        usb1: 1d6b:0002 speed=480 Linux Foundation 2.0 root hub
        3-1: 0bda:0179 speed=480 Realtek 802.11n NIC
        == regulators
        vcc_sd: state=enabled uV=3300000 users=2
        vcc_wifi: state=enabled uV=3300000 users=1
        otg_switch: state=enabled uV=5000000 users=1
        vcc_host: state=disabled uV=5000000 users=0
        == failed units
        iwd.service loaded failed failed Wireless service
        == unit logs
        [   16.100000] gizlet iwd[412]: Wireless daemon version 3.4
        [   16.250000] gizlet iwd[412]: Failed to open rfkill device: Permission denied
        == dmesg
        [    0.000000] Machine model: Game Console R36S V30
        [   18.412004] usb 3-1: new high-speed USB device number 2 using dwc2
        [   18.690211] rtl8xxxu 3-1:1.0: Firmware revision 11.1 (signature 0x88e1)
        """
        try Data(earlyLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        try Data(lateLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-late.log"))

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.linux?.usbDevices == ["0bda:0179(Realtek 802.11n NIC)"])
        #expect(report.linux?.wifiPower == [
            "vcc_wifi:enabled(3300mV)",
            "otg_switch:enabled(5000mV)",
            "vcc_host:disabled(5000mV)",
        ])
        #expect(report.linux?.iwdErrors.count == 1)
        #expect(report.summary.contains("usb=0bda:0179(Realtek 802.11n NIC)"))
        #expect(!report.summary.contains("usb=none"))
        #expect(report.summary.contains("wifi_power=vcc_wifi:enabled(3300mV),otg_switch:enabled(5000mV),vcc_host:disabled(5000mV)"))
        #expect(report.summary.contains("iwd_err="))
        #expect(report.summary.contains("Failed to open rfkill device"))
        #expect(report.summary.contains("rtl8xxxu 3-1:1.0: Firmware revision 11.1"))
        #expect(report.summary.contains("failed_units=iwd.service"))

        // Non-empty early failed_units must merge with additional late failures (not drop the late one).
        let earlyWithFailure = earlyLog.replacingOccurrences(of: "failed_units=none", with: "failed_units=early.service")
        try Data(earlyWithFailure.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        let mergedReport = CardBootLogs.inspect(volumes: [vol])
        #expect(mergedReport.summary.contains("failed_units=early.service,iwd.service"))
    }

    @Test func abbreviatesLongFileInventorySoDiagnosticSectionsSurvive4000CharBudget() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let diagDir = vol.mountPoint.appendingPathComponent("diagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: diagDir, withIntermediateDirectories: true)

        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try Data(sampleGizletLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        for i in 0..<40 {
            let longName = String(format: "very-long-extra-diagnostic-log-filename-%02d-abcdef.log", i)
            try Data("x\n".utf8).write(to: vol.mountPoint.appendingPathComponent(longName))
        }
        for i in 0..<25 {
            let longSnap = String(format: "very-long-hardware-snapshot-filename-%02d-123456.log", i)
            try Data("y\n".utf8).write(to: diagDir.appendingPathComponent(longSnap))
        }

        let report = CardBootLogs.inspect(volumes: [vol])
        #expect(report.summary.count <= CardBootLogs.maxSummaryLength)
        #expect(report.summary.contains("more"))
        #expect(report.summary.contains("[uboot]"))
        #expect(report.summary.contains("[linux]"))
        #expect(report.summary.contains("Game Console G80C"))
        #expect(report.summary.contains("[dmesg_key]"))
    }

    @Test func clearOldLogsCleansExtraLogsAndDiagnosticsWhilePreservingProtectedFilesAndSymlinks() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        let outside = try temporaryDirectory("clear-outside")
        let fm = FileManager.default

        let diagDir = vol.mountPoint.appendingPathComponent("diagnostics", isDirectory: true)
        try fm.createDirectory(at: diagDir, withIntermediateDirectories: true)

        // Files that MUST be deleted
        for name in ["uboot.log", "gizlet.log", "gizlet-late.log", "gizlet-shutdown.log", "gizlet-diag.log", "emmc-0.dtb", "emmc-5.dtb", "emmc-boot.txt"] {
            try Data("old".utf8).write(to: vol.mountPoint.appendingPathComponent(name))
        }
        try Data("wifi".utf8).write(to: diagDir.appendingPathComponent("wifi.log"))
        try Data("{}".utf8).write(to: diagDir.appendingPathComponent("usb.json"))

        // Files that MUST be preserved
        for keep in ["setup.ini", "authorized_keys", "secret.key", "features", "freq.txt", "diag-safe", "force-r36s", "Image", "boot.scr", "r36s.dtb", "user-note.txt"] {
            try Data("keep".utf8).write(to: vol.mountPoint.appendingPathComponent(keep))
        }

        // Symlink inside diagnostics pointing outside volume: must never follow or delete target
        let victim = outside.appendingPathComponent("outside-victim.log")
        try Data("DO_NOT_DELETE".utf8).write(to: victim)
        try fm.createSymbolicLink(at: diagDir.appendingPathComponent("escape.log"), withDestinationURL: victim)

        let removed = try CardBootLogs.clearOldLogs(on: vol)
        #expect(Set(removed) == [
            "uboot.log", "gizlet.log", "gizlet-late.log", "gizlet-shutdown.log", "gizlet-diag.log",
            "emmc-0.dtb", "emmc-5.dtb", "emmc-boot.txt",
            "diagnostics/wifi.log", "diagnostics/usb.json",
        ])

        for keep in ["setup.ini", "authorized_keys", "secret.key", "features", "freq.txt", "diag-safe", "force-r36s", "Image", "boot.scr", "r36s.dtb", "user-note.txt"] {
            #expect(fm.fileExists(atPath: vol.mountPoint.appendingPathComponent(keep).path), "\(keep) should be preserved")
        }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "DO_NOT_DELETE")

        // When diagnostics/ becomes empty (no symlink left behind), clearOldLogs removes the empty directory
        try fm.removeItem(at: diagDir.appendingPathComponent("escape.log"))
        try Data("a".utf8).write(to: diagDir.appendingPathComponent("temp.log"))
        _ = try CardBootLogs.clearOldLogs(on: vol)
        #expect(!fm.fileExists(atPath: diagDir.path))

        // Symlinked diagnostics directory pointing outside must never be entered or cleaned
        let outsideDiag = outside.appendingPathComponent("ext-diag", isDirectory: true)
        try fm.createDirectory(at: outsideDiag, withIntermediateDirectories: true)
        let outsideSnap = outsideDiag.appendingPathComponent("keep.log")
        try Data("OUTSIDE_KEEP".utf8).write(to: outsideSnap)
        try fm.createSymbolicLink(at: diagDir, withDestinationURL: outsideDiag)

        let inspectWithSymDir = CardBootLogs.inspect(volumes: [vol])
        #expect(!inspectWithSymDir.files.contains(where: { $0.displayName.contains("keep.log") }))
        _ = try CardBootLogs.clearOldLogs(on: vol)
        #expect(try String(contentsOf: outsideSnap, encoding: .utf8) == "OUTSIDE_KEEP")
    }

    @Test func readsAndWritesBoardConfigSafelyAndHidesOnOlderCards() throws {
        let fm = FileManager.default
        let oldCard = try makeVolumeDir("GIZLETBOOT")
        try Data("card-inbox\n".utf8).write(to: oldCard.mountPoint.appendingPathComponent("features"))
        #expect(CardBootLogs.readBoardConfig(volume: oldCard) == nil)

        let vol = try makeVolumeDir("GIZLETBOOT")
        let dtbs = vol.mountPoint.appendingPathComponent("dtbs", isDirectory: true)
        try fm.createDirectory(at: dtbs, withIntermediateDirectories: true)
        let manifest = """
        {
          "schema_version": 1,
          "default_dtb": "r36s-v30.dtb",
          "boards": [
            {"id": "r36s-v30", "dtb": "r36s-v30.dtb", "name": "R36S / V30", "hint": {"en": "Panel 0 & Panel 4", "zh-CN": "原版与 V30"}, "root": "PARTUUID=36335030-02"},
            {"id": "r36-g80ca", "dtb": "g80c.dtb", "name": "R36S Clone (G80C)", "hint": {"en": "G80CA-MB"}, "root": "PARTUUID=36335030-02"}
          ]
        }
        """
        try Data(manifest.utf8).write(to: dtbs.appendingPathComponent("boards.json"))
        try Data("\u{FEFF}# comment\r\n  G80C.DTB \r\n".utf8).write(to: dtbs.appendingPathComponent("selection.txt"))
        try Data("dtb".utf8).write(to: dtbs.appendingPathComponent("r36s-v30.dtb"))
        try Data("dtb".utf8).write(to: dtbs.appendingPathComponent("g80c.dtb"))
        try Data("dtb".utf8).write(to: dtbs.appendingPathComponent("my-custom.dtb"))

        let config = try #require(CardBootLogs.readBoardConfig(volume: vol))
        #expect(config.selection == .dtb("g80c.dtb"))
        #expect(config.invalidToken == nil)
        #expect(config.catalog?.boards.count == 2)
        #expect(config.availableDTBs == ["g80c.dtb", "my-custom.dtb", "r36s-v30.dtb"])

        // Invalid filename rejected before opening files
        #expect(throws: BootLogsError.unsafePath("../evil.dtb")) {
            try CardBootLogs.setBoardSelection(.dtb("../evil.dtb"), on: vol)
        }

        // Symlinked dtbs/selection.txt must be refused without modifying outside target
        let outside = try temporaryDirectory("sel-outside")
        let victim = outside.appendingPathComponent("victim.txt")
        try Data("UNTOUCHED".utf8).write(to: victim)
        try fm.removeItem(at: dtbs.appendingPathComponent("selection.txt"))
        try fm.createSymbolicLink(at: dtbs.appendingPathComponent("selection.txt"), withDestinationURL: victim)
        #expect(throws: BootLogsError.unsafePath("dtbs/selection.txt")) {
            try CardBootLogs.setBoardSelection(.dtb("g80c.dtb"), on: vol)
        }
        #expect(try String(contentsOf: victim, encoding: .utf8) == "UNTOUCHED")
    }

    @Test func discoversMergesAndExportsShutdownDiagnosticLog() throws {
        let vol = try makeVolumeDir("GIZLETBOOT")
        try Data(sampleUBootV2.utf8).write(to: vol.mountPoint.appendingPathComponent("uboot.log"))
        try Data(sampleGizletLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet.log"))
        try Data(sampleGizletLateLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-late.log"))
        let shutdownLog = """
        == Gizlet OS shutdown diagnostic log
        == network
        2: wlan0: <BROADCAST,MULTICAST,UP,LOWER_UP>
            link/ether aa:bb:cc:dd:ee:ff brd ff:ff:ff:ff:ff:ff
            inet 192.168.10.25/24 brd 192.168.10.255 scope global wlan0
        -- routes
        default via 192.168.10.1 dev wlan0 src 192.168.10.25
        -- listening sockets
        LISTEN 0 128 0.0.0.0:22 0.0.0.0:*
        -- iwctl station wlan0
                    Connected network     My Mesh WiFi
                    ConnectedBss          11:22:33:44:55:66
        == failed units
        ssh.service loaded failed failed OpenBSD Secure Shell server
        == unit logs
        [  412.100000] gizlet iwd[412]: Roaming failed timeout on 203.0.113.88
        """
        try Data(shutdownLog.utf8).write(to: vol.mountPoint.appendingPathComponent("gizlet-shutdown.log"))

        let report = CardBootLogs.inspect(volumes: [vol], clientInfo: "Gizlet macOS 0.6.0")
        #expect(report.files.map(\.displayName) == ["uboot.log", "gizlet.log", "gizlet-late.log", "gizlet-shutdown.log"])
        #expect(report.files[3].kind == .linuxShutdownLog)
        #expect(report.summary.contains("failed_units=ssh.service"))
        #expect(report.summary.contains("iwd_err="))
        #expect(report.summary.contains("Roaming failed timeout"))
        #expect(!report.summary.contains("203.0.113.88"))

        let outDir = try temporaryDirectory("shutdown-zip")
        let zipURL = outDir.appendingPathComponent("gizlet-diagnostics.zip")
        try CardBootLogs.exportZip(report: report, to: zipURL)
        let archive = try ZipArchive(url: zipURL)
        let shutText = String(decoding: try archive.read(try #require(archive.entry(named: "gizlet-shutdown.log")), limit: 1 << 20), as: UTF8.self)
        #expect(shutText.contains("192.168.10.25/24"))
        #expect(shutText.contains("0.0.0.0:22"))
        #expect(shutText.contains("Connected network     [REDACTED]"))
        #expect(shutText.contains("[REDACTED_IP]"))
        #expect(!shutText.contains("My Mesh WiFi"))
        #expect(!shutText.contains("11:22:33:44:55:66"))
        #expect(!shutText.contains("203.0.113.88"))
        try runTool("/usr/bin/unzip", ["-t", zipURL.path])
    }
}
