import Foundation
@testable import GizletCore
import Testing

// MARK: - Programmatic FDT v17 Builder (Test Helper)

private struct TestFDTNode {
    var name: String
    var properties: [(String, Data)] = []
    var children: [TestFDTNode] = []
}

private extension Data {
    static func stringProp(_ value: String) -> Data {
        var d = Data(value.utf8)
        d.append(0)
        return d
    }

    static func stringListProp(_ values: [String]) -> Data {
        var d = Data()
        for value in values {
            d.append(contentsOf: value.utf8)
            d.append(0)
        }
        return d
    }

    static func u32Prop(_ values: [UInt32]) -> Data {
        var d = Data()
        for value in values {
            d.append(contentsOf: [
                UInt8((value >> 24) & 0xFF),
                UInt8((value >> 16) & 0xFF),
                UInt8((value >> 8) & 0xFF),
                UInt8(value & 0xFF),
            ])
        }
        return d
    }

    static func emptyProp() -> Data { Data() }
}

private func buildFDT(root: TestFDTNode) -> Data {
    var structBlock = Data()
    var stringsBlock = Data()
    var stringOffsets: [String: UInt32] = [:]

    func appendU32(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ])
    }

    func align4(_ data: inout Data) {
        while data.count % 4 != 0 { data.append(0) }
    }

    func internString(_ name: String) -> UInt32 {
        if let existing = stringOffsets[name] { return existing }
        let offset = UInt32(stringsBlock.count)
        stringsBlock.append(contentsOf: name.utf8)
        stringsBlock.append(0)
        stringOffsets[name] = offset
        return offset
    }

    func emit(_ node: TestFDTNode) {
        appendU32(1, to: &structBlock) // FDT_BEGIN_NODE
        structBlock.append(contentsOf: node.name.utf8)
        structBlock.append(0)
        align4(&structBlock)
        for (propName, value) in node.properties {
            appendU32(3, to: &structBlock) // FDT_PROP
            appendU32(UInt32(value.count), to: &structBlock)
            appendU32(internString(propName), to: &structBlock)
            structBlock.append(value)
            align4(&structBlock)
        }
        for child in node.children {
            emit(child)
        }
        appendU32(2, to: &structBlock) // FDT_END_NODE
    }

    emit(root)
    appendU32(9, to: &structBlock) // FDT_END

    let headerSize: UInt32 = 40
    let memRsvSize: UInt32 = 16 // single 0,0 terminator entry
    let offMemRsv = headerSize
    let offDtStruct = offMemRsv + memRsvSize
    let sizeDtStruct = UInt32(structBlock.count)
    let offDtStrings = offDtStruct + sizeDtStruct
    let sizeDtStrings = UInt32(stringsBlock.count)
    let totalSize = offDtStrings + sizeDtStrings

    var out = Data()
    appendU32(0xD00D_FEED, to: &out) // magic
    appendU32(totalSize, to: &out)   // totalsize
    appendU32(offDtStruct, to: &out) // off_dt_struct
    appendU32(offDtStrings, to: &out)// off_dt_strings
    appendU32(offMemRsv, to: &out)   // off_mem_rsvmap
    appendU32(17, to: &out)          // version
    appendU32(16, to: &out)          // last_comp_version
    appendU32(0, to: &out)           // boot_cpuid_phys
    appendU32(sizeDtStrings, to: &out)
    appendU32(sizeDtStruct, to: &out)
    out.append(Data(repeating: 0, count: Int(memRsvSize)))
    out.append(structBlock)
    out.append(stringsBlock)
    return out
}

/// Builds the real 24-command G80C Panel 8 ST7703 binary `panel-init-sequence` (370 bytes).
private func g80cPanel8InitSequence() -> Data {
    let entries: [(hex: String, wait: UInt8)] = [
        ("b9f11283", 0),
        ("b1000000da80", 0),
        ("b2001370", 0),
        ("b31010282803ff00000000", 0),
        ("b480", 0),
        ("b50a0a", 0),
        ("b68282", 0),
        ("b82662f063", 0),
        ("ba338105f90e0e2000000000000000442500900a0000014f01000037", 0),
        ("bc47", 0),
        ("bf021100", 0),
        ("c0737350500000125000", 0),
        ("c15300323277d1cccc77773333", 0),
        ("c68200bfff00ff", 0),
        ("c7b8000a000000", 0),
        ("c810401e02", 0),
        ("cc0b", 0),
        ("e000070d37353f4144060c0d0f111012141a00070d37353f4144060c0d0f111012141a", 0),
        ("e307070b0b0b0b00000000ff00c010", 0),
        ("e9c810020000b0b11131232880b0b127080004020000000004020000008888ba60240888888888888888ba713518888888888800000001000000000000000000", 0),
        ("ea970a820203070000000000008188ba17538888888888888088ba0642888888888888230000028000000000000000000000000000000000000000000000", 0),
        ("efffff01", 0),
        ("11", 0xC8),
        ("29", 0x14),
    ]
    var data = Data()
    for (hex, wait) in entries {
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            bytes.append(UInt8(hex[idx..<next], radix: 16)!)
            idx = next
        }
        // Deliberately use 0x39 even for short commands to verify normalization to 0x05/0x15/0x39.
        data.append(contentsOf: [0x39, wait, UInt8(bytes.count)])
        data.append(contentsOf: bytes)
    }
    return data
}

/// Constructs a realistic G80C / stock R36S DTB blob with full phandle cross-references.
func makeSampleG80CDTB() -> Data {
    let phGPIO0: UInt32 = 10
    let phGPIO2: UInt32 = 12
    let phGPIO3: UInt32 = 13
    let phVcc18Lcd0: UInt32 = 20
    let phTiming0: UInt32 = 30
    let phAudioAmp: UInt32 = 40

    let root = TestFDTNode(
        name: "",
        properties: [
            ("model", .stringProp("G80CA-MB V1.3-20251212 Panel 8")),
            ("compatible", .stringListProp(["gameconsole,g80c", "rockchip,rk3326"])),
        ],
        children: [
            TestFDTNode(name: "aliases", properties: [
                ("gpio0", .stringProp("/pinctrl/gpio@ff040000")),
                ("gpio2", .stringProp("/pinctrl/gpio@ff260000")),
                ("gpio3", .stringProp("/pinctrl/gpio@ff270000")),
            ]),
            TestFDTNode(name: "pinctrl", children: [
                TestFDTNode(name: "gpio@ff040000", properties: [("gpio-controller", .emptyProp()), ("phandle", .u32Prop([phGPIO0]))]),
                TestFDTNode(name: "gpio@ff260000", properties: [("gpio-controller", .emptyProp()), ("phandle", .u32Prop([phGPIO2]))]),
                TestFDTNode(name: "gpio@ff270000", properties: [("gpio-controller", .emptyProp()), ("phandle", .u32Prop([phGPIO3]))]),
            ]),
            TestFDTNode(name: "vcc18-lcd0", properties: [
                ("compatible", .stringProp("regulator-fixed")),
                ("regulator-name", .stringProp("vcc18_lcd0")),
                ("regulator-min-microvolt", .u32Prop([1_800_000])),
                ("regulator-max-microvolt", .u32Prop([1_800_000])),
                ("enable-active-high", .emptyProp()),
                ("gpio", .u32Prop([phGPIO3, 3, 0])), // GPIO3_PA3, active-high via enable-active-high
                ("phandle", .u32Prop([phVcc18Lcd0])),
            ]),
            TestFDTNode(name: "dsi@ff450000", children: [
                TestFDTNode(
                    name: "panel@0",
                    properties: [
                        ("compatible", .stringProp("simple-panel-dsi")),
                        ("reset-gpios", .u32Prop([phGPIO3, 27, 1])), // GPIO3_PD3 ACTIVE_LOW
                        ("power-supply", .u32Prop([phVcc18Lcd0])),
                        ("panel-init-sequence", g80cPanel8InitSequence()),
                    ],
                    children: [
                        TestFDTNode(
                            name: "display-timings",
                            properties: [("native-mode", .u32Prop([phTiming0]))],
                            children: [
                                TestFDTNode(name: "timing0", properties: [
                                    ("phandle", .u32Prop([phTiming0])),
                                    ("clock-frequency", .u32Prop([30_000_000])),
                                    ("hactive", .u32Prop([640])),
                                    ("vactive", .u32Prop([480])),
                                    ("hfront-porch", .u32Prop([150])),
                                    ("hsync-len", .u32Prop([40])),
                                    ("hback-porch", .u32Prop([135])),
                                    ("vfront-porch", .u32Prop([20])),
                                    ("vsync-len", .u32Prop([6])),
                                    ("vback-porch", .u32Prop([12])),
                                ]),
                            ]
                        )
                    ]
                )
            ]),
            TestFDTNode(name: "i2c@ff180000", children: [
                TestFDTNode(
                    name: "pmic@20",
                    properties: [("compatible", .stringProp("rockchip,rk817"))],
                    children: [
                        TestFDTNode(name: "regulators", children: [
                            TestFDTNode(name: "LDO_REG7", properties: [
                                ("regulator-name", .stringProp("vcc1v8_lcd")),
                                ("regulator-min-microvolt", .u32Prop([1_800_000])),
                                ("regulator-max-microvolt", .u32Prop([1_800_000])),
                            ]),
                            TestFDTNode(name: "LDO_REG8", properties: [
                                ("regulator-name", .stringProp("vcc_lcd")),
                                ("regulator-min-microvolt", .u32Prop([3_300_000])),
                                ("regulator-max-microvolt", .u32Prop([3_300_000])),
                            ]),
                        ])
                    ]
                )
            ]),
            TestFDTNode(name: "joypad", properties: [
                ("compatible", .stringProp("odroidgo2-joypad")),
                ("amux-en-gpios", .u32Prop([phGPIO2, 11, 1])), // GPIO2_PB3 ACTIVE_LOW
                ("amux-channel-mapping", .u32Prop([2, 3, 1, 0])),
                ("invert-absx", .emptyProp()),
                ("invert-absy", .emptyProp()),
            ]),
            TestFDTNode(name: "audio-amplifier", properties: [
                ("compatible", .stringProp("simple-audio-amplifier")),
                ("enable-gpios", .u32Prop([phGPIO3, 7, 0])),
                ("phandle", .u32Prop([phAudioAmp])),
            ]),
            TestFDTNode(name: "rk817-sound-simple", properties: [
                ("status", .stringProp("okay")),
            ]),
            TestFDTNode(name: "rk817-sound-amplified", properties: [
                ("status", .stringProp("disabled")),
                ("simple-audio-card,aux-devs", .u32Prop([phAudioAmp])),
            ]),
        ]
    )
    return buildFDT(root: root)
}

@Suite struct FDTInspectorTests {
    @Test func inspectsStockG80CDTBWithPhandleResolution() throws {
        let dtb = makeSampleG80CDTB()
        let info = try FDTInspector.inspect(data: dtb, fileName: "rk3326-r36s-linux.dtb")

        #expect(info.fileName == "rk3326-r36s-linux.dtb")
        #expect(info.byteSize == dtb.count)
        #expect(info.sha256 == GizletCore.sha256(of: dtb))
        #expect(info.model == "G80CA-MB V1.3-20251212 Panel 8")
        #expect(info.compatible == ["gameconsole,g80c", "rockchip,rk3326"])

        // Panel GPIOs and phandle-resolved power-supply regulator
        #expect(info.panelResetGPIO == FDTGPIOSpec(bank: "GPIO3", pin: 27, activeLow: true))
        #expect(info.panelResetGPIO?.summary == "GPIO3_PD3(LOW)")
        let supply = try #require(info.panelPowerSupply)
        #expect(supply.propertyName == "power-supply")
        #expect(supply.regulatorName == "vcc18_lcd0")
        #expect(supply.gpio == FDTGPIOSpec(bank: "GPIO3", pin: 3, activeLow: false))
        #expect(supply.summary == "&vcc18_lcd0(GPIO3_PA3 HIGH)")

        // Panel init sequence (normalized SHA-256 matches G80C Panel 8 ST7703)
        let seq = try #require(info.panelInitSequence)
        #expect(seq.byteLength == 370)
        #expect(seq.commandCount == 24)
        #expect(seq.firstCommandHex == "b9f11283")
        #expect(seq.normalizedSHA256.hasPrefix("34cf191188f5"))

        // Display timing
        let timing = try #require(info.displayTiming)
        #expect(timing.summary == "640x480@30000k H:150,40,135 V:20,6,12")

        // PMIC & LDO7/LDO8
        #expect(info.pmicCompatible == ["rockchip,rk817"])
        #expect(info.ldoReg7?.summary == "1800mV")
        #expect(info.ldoReg8?.summary == "3300mV")

        // Joypad
        let joypad = try #require(info.joypad)
        #expect(joypad.amuxEnableGPIO == FDTGPIOSpec(bank: "GPIO2", pin: 11, activeLow: true))
        #expect(joypad.amuxChannelMapping == [2, 3, 1, 0])
        #expect(joypad.invertAbsX)
        #expect(joypad.invertAbsY)

        // Disabled rk817-sound-amplified must not report ext_amp=yes
        #expect(!info.speakerAmp.hasExternalAmplifier)
        #expect(info.speakerAmp.summary == "no")

        // Non-zero startIndex Data slice must produce identical results
        var padded = Data([0xAA, 0xBB, 0xCC, 0xDD])
        padded.append(dtb)
        let sliced = padded[4..<padded.count]
        let sliceInfo = try FDTInspector.inspect(data: sliced, fileName: "rk3326-r36s-linux.dtb")
        #expect(sliceInfo == info)
    }

    @Test func inspectsGizletR36MAX2StylePanelDescriptionAndExternalAmp() throws {
        let phGPIO2: UInt32 = 2
        let phGPIO3: UInt32 = 3
        let phVcc: UInt32 = 20
        let phAmp: UInt32 = 40

        let root = TestFDTNode(
            name: "",
            properties: [
                ("model", .stringProp("R36MAX2 (1024x768)")),
                ("compatible", .stringListProp(["gameconsole,r36max-1024", "rockchip,rk3326"])),
            ],
            children: [
                // No /aliases: verify fallback to PX30/RK3326 unit addresses
                TestFDTNode(name: "pinctrl", children: [
                    TestFDTNode(name: "gpio@ff260000", properties: [("gpio-controller", .emptyProp()), ("phandle", .u32Prop([phGPIO2]))]),
                    TestFDTNode(name: "gpio@ff270000", properties: [("gpio-controller", .emptyProp()), ("phandle", .u32Prop([phGPIO3]))]),
                ]),
                TestFDTNode(name: "vcc18-lcd0", properties: [
                    ("compatible", .stringProp("regulator-fixed")),
                    ("regulator-name", .stringProp("vcc18_lcd0")),
                    ("enable-active-high", .emptyProp()),
                    ("gpio", .u32Prop([phGPIO3, 3, 0])),
                    ("phandle", .u32Prop([phVcc])),
                ]),
                TestFDTNode(name: "dsi@ff450000", children: [
                    TestFDTNode(name: "panel@0", properties: [
                        ("compatible", .stringProp("rocknix,generic-dsi")),
                        ("vdd-supply", .u32Prop([phVcc])),
                        ("reset-gpios", .u32Prop([phGPIO3, 27, 1])),
                        ("panel_description", .stringListProp([
                            "G size=153,85 delays=20,20,20,120,20 format=rgb888 lanes=4 flags=0xa03",
                            "M clock=62000 horizontal=1024,90,80,80 vertical=768,16,8,8 default=1",
                            "I seq=11 wait=78",
                            "I seq=29 wait=14",
                        ])),
                    ]),
                ]),
                TestFDTNode(name: "i2c@ff180000", children: [
                    TestFDTNode(name: "pmic@20", properties: [("compatible", .stringProp("rockchip,rk809"))]),
                ]),
                TestFDTNode(name: "audio-amplifier", properties: [
                    ("compatible", .stringProp("simple-audio-amplifier")),
                    ("enable-gpios", .u32Prop([phGPIO3, 7, 0])), // GPIO3_PA7 HIGH
                    ("phandle", .u32Prop([phAmp])),
                ]),
                TestFDTNode(name: "rk817-sound-amplified", properties: [
                    ("status", .stringProp("okay")),
                    ("simple-audio-card,aux-devs", .u32Prop([phAmp])),
                ]),
            ]
        )

        let info = try FDTInspector.inspect(data: buildFDT(root: root), fileName: "r36max-1024.dtb")
        #expect(info.model == "R36MAX2 (1024x768)")
        #expect(info.panelPowerSupply?.propertyName == "vdd-supply")
        #expect(info.panelPowerSupply?.gpio?.summary == "GPIO3_PA3(HIGH)")
        #expect(info.displayTiming?.summary == "1024x768@62000k H:90,80,80 V:16,8,8")
        #expect(info.panelInitSequence?.commandCount == 2)
        #expect(info.panelInitSequence?.firstCommandHex == "11")
        #expect(info.pmicCompatible == ["rockchip,rk809"])
        #expect(info.speakerAmp.hasExternalAmplifier)
        #expect(info.speakerAmp.spkControlGPIO?.summary == "GPIO3_PA7(HIGH)")
        #expect(info.speakerAmp.summary == "yes(GPIO3_PA7 HIGH)")
    }

    @Test func detectsSpkCtlGPIOsAndUseExtAmplifier() throws {
        let phGPIO0: UInt32 = 1
        let phGPIO3: UInt32 = 3

        let withSpkCtl = TestFDTNode(
            name: "",
            properties: [("model", .stringProp("Clone With SpkCtl"))],
            children: [
                TestFDTNode(name: "gpio@ff040000", properties: [("gpio-controller", .emptyProp()), ("phandle", .u32Prop([phGPIO0]))]),
                TestFDTNode(name: "gpio@ff270000", properties: [("gpio-controller", .emptyProp()), ("phandle", .u32Prop([phGPIO3]))]),
                TestFDTNode(name: "panel@0", properties: [
                    ("enable-gpios", .u32Prop([phGPIO0, 13, 0])), // GPIO0_PB5 HIGH
                ]),
                TestFDTNode(name: "rk817-sound", properties: [
                    ("spk-ctl-gpios", .u32Prop([phGPIO3, 7, 0])),
                ]),
            ]
        )
        let info1 = try FDTInspector.inspect(data: buildFDT(root: withSpkCtl))
        #expect(info1.panelEnableGPIO?.summary == "GPIO0_PB5(HIGH)")
        #expect(info1.speakerAmp.hasExternalAmplifier)
        #expect(info1.speakerAmp.spkControlGPIO?.summary == "GPIO3_PA7(HIGH)")

        let withDisabledFlag = TestFDTNode(
            name: "",
            children: [
                TestFDTNode(name: "codec", properties: [("use-ext-amplifier", .u32Prop([0]))]),
            ]
        )
        #expect(!(try FDTInspector.inspect(data: buildFDT(root: withDisabledFlag))).speakerAmp.hasExternalAmplifier)

        let withEnabledFlag = TestFDTNode(
            name: "",
            children: [
                TestFDTNode(name: "codec", properties: [("use-ext-amplifier", .emptyProp())]),
            ]
        )
        #expect((try FDTInspector.inspect(data: buildFDT(root: withEnabledFlag))).speakerAmp.hasExternalAmplifier)
    }

    @Test func fixedRegulatorPolarityFollowsEnableActiveHighBinding() throws {
        let phGPIO3: UInt32 = 13
        let phReg: UInt32 = 20

        func inspectSupply(gpioCells: [UInt32], enableActiveHigh: Bool) throws -> FDTPowerSupply {
            var regProps: [(String, Data)] = [
                ("compatible", .stringProp("regulator-fixed")),
                ("regulator-name", .stringProp("vcc18_lcd0")),
                ("gpio", .u32Prop(gpioCells)),
                ("phandle", .u32Prop([phReg])),
            ]
            if enableActiveHigh {
                regProps.append(("enable-active-high", .emptyProp()))
            }
            let root = TestFDTNode(
                name: "",
                children: [
                    TestFDTNode(name: "pinctrl", children: [
                        TestFDTNode(name: "gpio@ff270000", properties: [
                            ("gpio-controller", .emptyProp()),
                            ("phandle", .u32Prop([phGPIO3])),
                        ]),
                    ]),
                    TestFDTNode(name: "vcc18-lcd0", properties: regProps),
                    TestFDTNode(name: "dsi@ff450000", children: [
                        TestFDTNode(name: "panel@0", properties: [
                            ("power-supply", .u32Prop([phReg])),
                        ]),
                    ]),
                ]
            )
            let info = try FDTInspector.inspect(data: buildFDT(root: root))
            return try #require(info.panelPowerSupply)
        }

        // 3-cell gpio = <&gpio3 3 0> WITHOUT enable-active-high defaults to active-LOW per regulator-fixed binding.
        let lowWithZeroFlag = try inspectSupply(gpioCells: [phGPIO3, 3, 0], enableActiveHigh: false)
        #expect(lowWithZeroFlag.gpio == FDTGPIOSpec(bank: "GPIO3", pin: 3, activeLow: true))
        #expect(lowWithZeroFlag.summary == "&vcc18_lcd0(GPIO3_PA3 LOW)")

        // 3-cell gpio = <&gpio3 3 1> WITHOUT enable-active-high is also active-LOW.
        let lowWithOneFlag = try inspectSupply(gpioCells: [phGPIO3, 3, 1], enableActiveHigh: false)
        #expect(lowWithOneFlag.gpio == FDTGPIOSpec(bank: "GPIO3", pin: 3, activeLow: true))

        // 3-cell gpio = <&gpio3 3 0> WITH enable-active-high is active-HIGH.
        let highWithZeroFlag = try inspectSupply(gpioCells: [phGPIO3, 3, 0], enableActiveHigh: true)
        #expect(highWithZeroFlag.gpio == FDTGPIOSpec(bank: "GPIO3", pin: 3, activeLow: false))
        #expect(highWithZeroFlag.summary == "&vcc18_lcd0(GPIO3_PA3 HIGH)")

        // 3-cell gpio = <&gpio3 3 1> WITH enable-active-high is still active-HIGH (binding ignores 3rd cell).
        let highWithOneFlag = try inspectSupply(gpioCells: [phGPIO3, 3, 1], enableActiveHigh: true)
        #expect(highWithOneFlag.gpio == FDTGPIOSpec(bank: "GPIO3", pin: 3, activeLow: false))

        // Legacy 2-cell gpio = <&gpio3 3> also follows enable-active-high.
        let twoCellLow = try inspectSupply(gpioCells: [phGPIO3, 3], enableActiveHigh: false)
        #expect(twoCellLow.gpio == FDTGPIOSpec(bank: "GPIO3", pin: 3, activeLow: true))
        let twoCellHigh = try inspectSupply(gpioCells: [phGPIO3, 3], enableActiveHigh: true)
        #expect(twoCellHigh.gpio == FDTGPIOSpec(bank: "GPIO3", pin: 3, activeLow: false))
    }

    @Test func rejectsMalformedTruncatedAndOversizedDTBsWithoutCrashing() {
        #expect(throws: FDTError.truncated) { try FDTInspector.inspect(data: Data()) }
        #expect(throws: FDTError.truncated) { try FDTInspector.inspect(data: Data(repeating: 0, count: 39)) }
        #expect(throws: FDTError.tooLarge(FDTInspector.maxDTBSize + 1)) {
            try FDTInspector.inspect(data: Data(repeating: 0, count: FDTInspector.maxDTBSize + 1))
        }
        #expect(throws: FDTError.invalidMagic(0xDEAD_BEEF)) {
            var bad = Data(repeating: 0, count: 64)
            bad[0] = 0xDE; bad[1] = 0xAD; bad[2] = 0xBE; bad[3] = 0xEF
            _ = try FDTInspector.inspect(data: bad)
        }

        // Valid DTB truncated at every byte boundary up to header + body must never crash
        let valid = makeSampleG80CDTB()
        for cut in [0, 1, 4, 39, 40, 44, 56, 60, 64, 100, valid.count / 2, valid.count - 1] {
            #expect(throws: FDTError.self) {
                try FDTInspector.inspect(data: valid.prefix(cut))
            }
        }

        // Integer overflow header offsets
        var overflowHeader = Data(valid.prefix(64))
        // size_dt_struct = 0xFFFFFFFF at offset 36
        overflowHeader[36] = 0xFF; overflowHeader[37] = 0xFF; overflowHeader[38] = 0xFF; overflowHeader[39] = 0xFF
        #expect(throws: FDTError.self) { try FDTInspector.inspect(data: overflowHeader) }

        // Property length 0xFFFFFFFF inside struct block (overflow attack)
        var evilProp = Data(repeating: 0, count: 80)
        func putBE(_ buf: inout Data, _ off: Int, _ val: UInt32) {
            buf[off] = UInt8((val >> 24) & 0xFF)
            buf[off + 1] = UInt8((val >> 16) & 0xFF)
            buf[off + 2] = UInt8((val >> 8) & 0xFF)
            buf[off + 3] = UInt8(val & 0xFF)
        }
        putBE(&evilProp, 0, 0xD00D_FEED)
        putBE(&evilProp, 4, 80)  // totalsize
        putBE(&evilProp, 8, 40)  // off_dt_struct
        putBE(&evilProp, 12, 72) // off_dt_strings
        putBE(&evilProp, 16, 40)
        putBE(&evilProp, 20, 17) // version
        putBE(&evilProp, 24, 16) // last_comp_version
        putBE(&evilProp, 32, 8)  // size_dt_strings
        putBE(&evilProp, 36, 32) // size_dt_struct
        putBE(&evilProp, 40, 1)  // FDT_BEGIN_NODE
        putBE(&evilProp, 44, 0)  // ""
        putBE(&evilProp, 48, 3)  // FDT_PROP
        putBE(&evilProp, 52, 0xFFFF_FFFF) // overflowing len
        putBE(&evilProp, 56, 0)  // nameoff
        #expect(throws: FDTError.self) { try FDTInspector.inspect(data: evilProp) }

        // Deterministic fuzzing: mutate valid DTB and verify zero crashes/traps
        var state: UInt64 = 0x1234_5678_9ABC_DEF0
        func nextRand() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state
        }
        for _ in 0..<200 {
            var mutated = valid
            let edits = Int(nextRand() % 8) + 1
            for _ in 0..<edits {
                let idx = Int(nextRand() % UInt64(mutated.count))
                mutated[idx] = UInt8(nextRand() & 0xFF)
            }
            _ = try? FDTInspector.inspect(data: mutated, fileName: "fuzz.dtb")
        }
    }

    @Test func extractsLdo9WifiRegulatorsAndUSBControllersForV30AndClones() throws {
        let phGPIO0: UInt32 = 10
        let phVbusWifi: UInt32 = 21
        let phVccHost: UInt32 = 22
        let phOtgPhy: UInt32 = 30

        // V30-style DTB: LDO_REG9 = vcc_wifi(3300mV), usb@ff300000 dr_mode=host, ehci/ohci okay
        let v30Root = TestFDTNode(
            name: "",
            properties: [("model", .stringProp("Game Console R36S V30"))],
            children: [
                TestFDTNode(name: "i2c@ff180000", children: [
                    TestFDTNode(name: "pmic@20", properties: [("compatible", .stringProp("rockchip,rk817"))], children: [
                        TestFDTNode(name: "regulators", children: [
                            TestFDTNode(name: "LDO_REG9", properties: [
                                ("regulator-name", .stringProp("vcc_wifi")),
                                ("regulator-min-microvolt", .u32Prop([3_300_000])),
                                ("regulator-max-microvolt", .u32Prop([3_300_000])),
                            ]),
                        ]),
                    ]),
                ]),
                TestFDTNode(name: "usb@ff300000", properties: [
                    ("status", .stringProp("okay")),
                    ("dr_mode", .stringProp("host")),
                ]),
                TestFDTNode(name: "usb@ff340000", properties: [("status", .stringProp("okay"))]),
                TestFDTNode(name: "usb@ff350000", properties: [("status", .stringProp("disabled"))]),
            ]
        )

        let v30Info = try FDTInspector.inspect(data: buildFDT(root: v30Root), fileName: "r36s-v30.dtb")
        #expect(v30Info.ldoReg9?.namedSummary == "vcc_wifi(3300mV)")
        #expect(v30Info.usbControllers.map(\.summary) == ["usb20_otg(host)", "usb_ehci(okay)", "usb_ohci(disabled)"])
        let v30Summary = v30Info.summaryLines(index: 0).joined(separator: "\n")
        #expect(v30Summary.contains("ldo9=vcc_wifi(3300mV)"))
        #expect(v30Summary.contains("usb=usb20_otg(host),usb_ehci(okay),usb_ohci(disabled)"))

        // G80C / R36MAX2-style DTB: LDO_REG9 = vdd1v5_dvp(1500mV), vbus_wifi (GPIO0_PA1 LOW), vcc_host (GPIO0_PB7 HIGH)
        let cloneRoot = TestFDTNode(
            name: "",
            properties: [("model", .stringProp("Game Console G80C"))],
            children: [
                TestFDTNode(name: "pinctrl", children: [
                    TestFDTNode(name: "gpio@ff040000", properties: [
                        ("gpio-controller", .emptyProp()),
                        ("phandle", .u32Prop([phGPIO0])),
                    ]),
                ]),
                TestFDTNode(name: "vbus-wifi", properties: [
                    ("compatible", .stringProp("regulator-fixed")),
                    ("regulator-name", .stringProp("vbus_wifi")),
                    ("gpio", .u32Prop([phGPIO0, 1, 0])), // GPIO0_PA1 active-low (no enable-active-high)
                    ("phandle", .u32Prop([phVbusWifi])),
                ]),
                TestFDTNode(name: "vcc5v0-host", properties: [
                    ("compatible", .stringProp("regulator-fixed")),
                    ("regulator-name", .stringProp("vcc_host")),
                    ("enable-active-high", .emptyProp()),
                    ("gpio", .u32Prop([phGPIO0, 15, 0])), // GPIO0_PB7 active-high
                    ("phandle", .u32Prop([phVccHost])),
                ]),
                TestFDTNode(name: "disabled-wifi", properties: [
                    ("compatible", .stringProp("regulator-fixed")),
                    ("regulator-name", .stringProp("wifi_unused")),
                    ("status", .stringProp("disabled")),
                ]),
                TestFDTNode(name: "i2c@ff180000", children: [
                    TestFDTNode(name: "pmic@20", properties: [("compatible", .stringProp("rockchip,rk817"))], children: [
                        TestFDTNode(name: "regulators", children: [
                            TestFDTNode(name: "LDO_REG9", properties: [
                                ("regulator-name", .stringProp("vdd1v5_dvp")),
                                ("regulator-min-microvolt", .u32Prop([1_500_000])),
                                ("regulator-max-microvolt", .u32Prop([1_500_000])),
                            ]),
                        ]),
                    ]),
                ]),
                TestFDTNode(name: "syscon@ff2c0000", children: [
                    TestFDTNode(name: "usb2phy@100", children: [
                        TestFDTNode(name: "otg-port", properties: [
                            ("phandle", .u32Prop([phOtgPhy])),
                            ("vbus-supply", .u32Prop([phVccHost])),
                        ]),
                    ]),
                ]),
                TestFDTNode(name: "usb@ff300000", properties: [
                    ("status", .stringProp("okay")),
                    ("dr_mode", .stringProp("host")),
                    ("phys", .u32Prop([phOtgPhy])),
                ]),
            ]
        )

        let cloneInfo = try FDTInspector.inspect(data: buildFDT(root: cloneRoot), fileName: "g80c.dtb")
        #expect(cloneInfo.ldoReg9?.namedSummary == "vdd1v5_dvp(1500mV)")
        #expect(cloneInfo.wifiRegulators.map(\.summary) == ["&vbus_wifi(GPIO0_PA1 LOW)", "&vcc_host(GPIO0_PB7 HIGH)"])
        #expect(cloneInfo.usbControllers.map(\.summary) == ["usb20_otg(host,vbus=vcc_host)"])
        let cloneSummary = cloneInfo.summaryLines(index: 0).joined(separator: "\n")
        #expect(cloneSummary.contains("ldo9=vdd1v5_dvp(1500mV)"))
        #expect(cloneSummary.contains("usb=usb20_otg(host,vbus=vcc_host)"))
        #expect(cloneSummary.contains("wifi_reg=&vbus_wifi(GPIO0_PA1 LOW),&vcc_host(GPIO0_PB7 HIGH)"))
    }
}
