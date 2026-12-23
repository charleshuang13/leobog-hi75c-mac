import Cocoa
import Foundation

// ---------------------------------------------------------------- constants

let VID_WIRED: UInt16 = 0x258A
let PID_WIRED: UInt16 = 0x010C
let VID_DONGLE: UInt16 = 0x3554
let PID_DONGLE: UInt16 = 0xFA09

let EFFECTS: [(Int, String)] = [
    (1, "常亮模式"), (2, "呼吸模式"), (3, "梦幻彩虹"), (4, "一触即发"),
    (5, "雨中漫步"), (6, "彩虹轮盘"), (7, "涟漪扩散"), (8, "繁星点点"),
    (9, "踏雪无痕"), (10, "川流不息"), (11, "随波逐流"), (12, "如影随形"),
    (13, "正弦光波"), (14, "左右扫描"), (15, "旋转风车"), (16, "七彩瀑布"),
    (17, "花开富贵"), (18, "旋转风暴"), (19, "自定义模式"), (20, "关闭"),
]

func effectName(_ id: Int) -> String {
    for (i, n) in EFFECTS where i == id { return n }
    return "未知"
}

// ---------------------------------------------------------------- protocol

final class Keyboard {
    static let shared = Keyboard()

    struct Status {
        var kind: String = "none"      // "wired" / "wireless" / "none"
        var model: Int? = nil
        var effect: Int? = nil
        var brightness: Int? = nil
    }

    private var ctx: OpaquePointer?
    let queue = DispatchQueue(label: "leobog.io")

    init() {
        var c: OpaquePointer?
        if libusb_init(&c) == 0 { ctx = c }
    }

    // -- raw usb

    private func openWired() -> OpaquePointer? {
        guard let ctx = ctx else { return nil }
        return libusb_open_device_with_vid_pid(ctx, VID_WIRED, PID_WIRED)
    }

    private func openDongle() -> OpaquePointer? {
        guard let ctx = ctx else { return nil }
        return libusb_open_device_with_vid_pid(ctx, VID_DONGLE, PID_DONGLE)
    }

    private func setFeature(_ h: OpaquePointer, _ payload: [UInt8]) -> Int32 {
        var buf = [UInt8](repeating: 0, count: 520)
        buf[0] = 0x06
        for i in 0..<min(519, payload.count) { buf[i + 1] = payload[i] }
        return buf.withUnsafeMutableBufferPointer { p in
            libusb_control_transfer(h, 0x21, 0x09, 0x0306, 1, p.baseAddress, 520, 1500)
        }
    }

    private func getFeature(_ h: OpaquePointer) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: 520)
        let rc = buf.withUnsafeMutableBufferPointer { p in
            libusb_control_transfer(h, 0xA1, 0x01, 0x0306, 1, p.baseAddress, 520, 1500)
        }
        if rc < 0 { return [] }
        return Array(buf[0..<Int(rc)])
    }

    private func pack(_ cmd: UInt8, _ data: [UInt8]) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 519)
        p[0] = cmd
        p[3] = 0x01
        p[5] = UInt8(data.count & 0xFF)
        p[6] = UInt8((data.count >> 8) & 0xFF)
        for (i, b) in data.enumerated() where i < 512 { p[7 + i] = b }
        return p
    }

    private func read(_ h: OpaquePointer, cmd: UInt8, len: Int, sub: UInt8 = 0) -> [UInt8] {
        var p = pack(cmd, [])
        p[1] = sub
        p[5] = UInt8(len & 0xFF)
        p[6] = UInt8((len >> 8) & 0xFF)
        _ = setFeature(h, p)
        usleep(30000)
        return getFeature(h)
    }

    private func write(_ h: OpaquePointer, cmd: UInt8, data: [UInt8]) {
        _ = setFeature(h, pack(cmd, data))
    }

    // -- public api

    func probe() -> Status {
        if let h = openWired() {
            defer { libusb_close(h) }
            let r = read(h, cmd: 0x82, len: 6, sub: 1)
            let model: Int? = r.count > 13 ? Int(r[13]) : nil
            var st = Status()
            st.kind = "wired"
            st.model = model
            let c = read(h, cmd: 0x84, len: 128)
            if c.count >= 136 {
                let cfg = Array(c[8..<136])
                let e = Int(cfg[10])
                st.effect = e
                let idx = 64 + 2 * (e - 1)
                if idx >= 64 && idx < 128 { st.brightness = Int(cfg[idx]) }
            }
            return st
        }
        if let h = openDongle() {
            libusb_close(h)
            var st = Status()
            st.kind = "wireless"
            return st
        }
        return Status()
    }

    @discardableResult
    func setEffect(_ id: Int) -> Bool {
        guard let h = openWired() else { return false }
        defer { libusb_close(h) }
        let c = read(h, cmd: 0x84, len: 128)
        guard c.count >= 136 else { return false }
        var cfg = Array(c[8..<136])
        cfg[10] = UInt8(max(1, min(20, id)))
        write(h, cmd: 0x04, data: cfg)
        return true
    }

    @discardableResult
    func setBrightness(_ level: Int) -> Bool {
        guard let h = openWired() else { return false }
        defer { libusb_close(h) }
        let c = read(h, cmd: 0x84, len: 128)
        guard c.count >= 136 else { return false }
        var cfg = Array(c[8..<136])
        let e = Int(cfg[10])
        let idx = 64 + 2 * (e - 1)
        guard idx >= 64 && idx < 128 else { return false }
        cfg[idx] = UInt8(max(0, min(9, level)))
        write(h, cmd: 0x04, data: cfg)
        return true
    }

    /// Single colour: wired -> Self-define + per-LED frame; wireless -> 0x88 frame.
    @discardableResult
    func setColor(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool {
        if let h = openWired() {
            defer { libusb_close(h) }
            let c = read(h, cmd: 0x84, len: 128)
            guard c.count >= 136 else { return false }
            var cfg = Array(c[8..<136])
            if cfg[10] != 19 {
                cfg[10] = 19
                write(h, cmd: 0x04, data: cfg)
                usleep(100000)
            }
            var data = [UInt8](repeating: 0, count: 378)
            for i in 0..<90 {
                data[i * 3] = r
                data[i * 3 + 1] = g
                data[i * 3 + 2] = b
            }
            data[376] = 0x5A
            data[377] = 0xA5
            for _ in 0..<3 {
                write(h, cmd: 0x08, data: data)
                usleep(150000)
            }
            return true
        }
        if let h = openDongle() {
            defer { libusb_close(h) }
            var f = [UInt8](repeating: 0, count: 20)
            f[0] = 0x13; f[1] = 0x88; f[2] = 0x01; f[3] = 0x00; f[4] = 0x23
            f[5] = r; f[6] = g; f[7] = b
            var sum = 0
            for i in 0..<19 { sum += Int(f[i]) }
            f[19] = UInt8(sum & 0xFF)
            for _ in 0..<30 {
                _ = f.withUnsafeMutableBufferPointer { p in
                    libusb_control_transfer(h, 0x21, 0x09, 0x0213, 1, p.baseAddress, 20, 1000)
                }
                usleep(60000)
            }
            return true
        }
        return false
    }

    func off() -> Bool {
        if setEffect(20) { return true }
        return setColor(0, 0, 0)
    }
}

// ---------------------------------------------------------------- ui

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var statusLabel: NSTextField!
    var effectPopup: NSPopUpButton!
    var brightnessSlider: NSSlider!
    var brightnessValue: NSTextField!
    var colorWell: NSColorWell!
    var hintLabel: NSTextField!
    var timer: Timer?
    var busy = false
    var lastKind = "none"

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildWindow()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.pollStatus()
        }
    }

    // -- window layout

    func buildWindow() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 388),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "LEOBOG Hi75C Pro"
        window.center()
        window.isReleasedWhenClosed = false

        let content = window.contentView!
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 14
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22),
            root.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
        ])

        // status
        statusLabel = NSTextField(labelWithString: "正在检测键盘…")
        statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        root.addArrangedSubview(statusLabel)

        // effect row
        let effectRow = NSStackView()
        effectRow.orientation = .horizontal
        effectRow.spacing = 10
        let effectTitle = NSTextField(labelWithString: "灯效")
        effectTitle.widthAnchor.constraint(equalToConstant: 44).isActive = true
        effectPopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for (id, name) in EFFECTS { effectPopup.addItem(withTitle: "\(id)  \(name)") }
        effectPopup.widthAnchor.constraint(equalToConstant: 230).isActive = true
        effectPopup.target = self
        effectPopup.action = #selector(effectChanged(_:))
        effectRow.addArrangedSubview(effectTitle)
        effectRow.addArrangedSubview(effectPopup)
        root.addArrangedSubview(effectRow)

        // brightness row
        let brightRow = NSStackView()
        brightRow.orientation = .horizontal
        brightRow.spacing = 10
        let brightTitle = NSTextField(labelWithString: "亮度")
        brightTitle.widthAnchor.constraint(equalToConstant: 44).isActive = true
        brightnessSlider = NSSlider(value: 4, minValue: 0, maxValue: 9,
                                    target: self, action: #selector(brightnessChanged(_:)))
        brightnessSlider.numberOfTickMarks = 10
        brightnessSlider.allowsTickMarkValuesOnly = true
        brightnessSlider.widthAnchor.constraint(equalToConstant: 200).isActive = true
        brightnessValue = NSTextField(labelWithString: "4")
        brightRow.addArrangedSubview(brightTitle)
        brightRow.addArrangedSubview(brightnessSlider)
        brightRow.addArrangedSubview(brightnessValue)
        root.addArrangedSubview(brightRow)

        // colour row
        let colorRow = NSStackView()
        colorRow.orientation = .horizontal
        colorRow.spacing = 10
        let colorTitle = NSTextField(labelWithString: "颜色")
        colorTitle.widthAnchor.constraint(equalToConstant: 44).isActive = true
        colorWell = NSColorWell(frame: NSRect(x: 0, y: 0, width: 56, height: 26))
        colorWell.color = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        colorWell.target = self
        colorWell.action = #selector(colorChanged(_:))
        colorWell.widthAnchor.constraint(equalToConstant: 56).isActive = true
        colorWell.heightAnchor.constraint(equalToConstant: 26).isActive = true
        let applyBtn = NSButton(title: "应用颜色", target: self, action: #selector(applyColor(_:)))
        colorRow.addArrangedSubview(colorTitle)
        colorRow.addArrangedSubview(colorWell)
        colorRow.addArrangedSubview(applyBtn)
        root.addArrangedSubview(colorRow)

        // preset colours
        let presetRow = NSStackView()
        presetRow.orientation = .horizontal
        presetRow.spacing = 8
        let presets: [(String, NSColor)] = [
            ("红", NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)),
            ("绿", NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)),
            ("蓝", NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)),
            ("黄", NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1)),
            ("品红", NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)),
            ("青", NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1)),
            ("白", NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)),
        ]
        for (title, c) in presets {
            let b = NSButton(title: title, target: self, action: #selector(presetClicked(_:)))
            b.bezelStyle = .rounded
            b.contentTintColor = c
            presetRow.addArrangedSubview(b)
        }
        root.addArrangedSubview(presetRow)

        // bottom buttons
        let btnRow = NSStackView()
        btnRow.orientation = .horizontal
        btnRow.spacing = 10
        let offBtn = NSButton(title: "关灯", target: self, action: #selector(offClicked(_:)))
        offBtn.bezelStyle = .rounded
        let refreshBtn = NSButton(title: "刷新", target: self, action: #selector(refreshClicked(_:)))
        refreshBtn.bezelStyle = .rounded
        btnRow.addArrangedSubview(offBtn)
        btnRow.addArrangedSubview(refreshBtn)
        root.addArrangedSubview(btnRow)

        // hint
        hintLabel = NSTextField(wrappingLabelWithString:
            "无线连接需要键盘处于「自定义模式」：先插线一次，把灯效切到 19 自定义模式。")
        hintLabel.font = NSFont.systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.preferredMaxLayoutWidth = 430
        root.addArrangedSubview(hintLabel)

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // -- state refresh

    func pollStatus() {
        guard !busy else { return }
        DispatchQueue.global().async { [weak self] in
            let st = Keyboard.shared.probe()
            DispatchQueue.main.async { self?.apply(st) }
        }
    }

    func refresh() { pollStatus() }

    func apply(_ st: Keyboard.Status) {
        lastKind = st.kind
        let wired = st.kind == "wired"
        let wireless = st.kind == "wireless"
        effectPopup.isEnabled = wired
        brightnessSlider.isEnabled = wired
        if wired {
            let model = (st.model == 0xA3) ? "Hi75C Pro" : String(format: "型号 0x%02X", st.model ?? 0)
            var s = "已连接：有线 · \(model)"
            if let e = st.effect { s += " · 灯效 \(e) \(effectName(e))" }
            if let b = st.brightness { s += " · 亮度 \(b)" }
            statusLabel.stringValue = s
            if let e = st.effect, e >= 1, e <= 20 {
                effectPopup.selectItem(at: e - 1)
            }
            if let b = st.brightness {
                brightnessSlider.doubleValue = Double(b)
                brightnessValue.stringValue = "\(b)"
            }
            hintLabel.stringValue = "有线连接。灯效、亮度可直接调；颜色会切到自定义模式(19)后逐灯刷新。"
        } else if wireless {
            statusLabel.stringValue = "已连接：2.4G 无线接收器（灯效/亮度需插线）"
            hintLabel.stringValue = "无线：只有「颜色」能发，且键盘必须已在自定义模式(19)。"
        } else {
            statusLabel.stringValue = "未找到键盘（有线 258A:010C / 接收器 3554:FA09）"
            hintLabel.stringValue = "请检查键盘是否打开并连接。"
        }
    }

    // -- actions

    func runAsync(_ work: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        guard !busy else { return }
        busy = true
        DispatchQueue.global().async { [weak self] in
            let ok = work()
            DispatchQueue.main.async {
                self?.busy = false
                done(ok)
                self?.pollStatus()
            }
        }
    }

    @objc func effectChanged(_ sender: NSPopUpButton) {
        let id = sender.indexOfSelectedItem + 1
        runAsync({ Keyboard.shared.setEffect(id) }, done: { ok in
            if !ok { NSSound.beep() }
        })
    }

    @objc func brightnessChanged(_ sender: NSSlider) {
        let v = Int(sender.doubleValue)
        brightnessValue.stringValue = "\(v)"
        let target = v
        // debounce: only send latest value after slider settles
        NSObject.cancelPreviousPerformRequests(withTarget: self,
                                               selector: #selector(applyBrightness(_:)),
                                               object: nil)
        perform(#selector(applyBrightness(_:)), with: NSNumber(value: target), afterDelay: 0.3)
    }

    @objc func applyBrightness(_ num: NSNumber) {
        let v = num.intValue
        runAsync({ Keyboard.shared.setBrightness(v) }, done: { ok in
            if !ok { NSSound.beep() }
        })
    }

    @objc func colorChanged(_ sender: NSColorWell) {
        // handled by "应用颜色"
    }

    @objc func applyColor(_ sender: Any?) {
        sendColor(colorWell.color)
    }

    @objc func presetClicked(_ sender: NSButton) {
        switch sender.title {
        case "红": sendColor(NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        case "绿": sendColor(NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        case "蓝": sendColor(NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
        case "黄": sendColor(NSColor(srgbRed: 1, green: 1, blue: 0, alpha: 1))
        case "品红": sendColor(NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1))
        case "青": sendColor(NSColor(srgbRed: 0, green: 1, blue: 1, alpha: 1))
        case "白": sendColor(NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        default: break
        }
    }

    func sendColor(_ color: NSColor) {
        guard let c = color.usingColorSpace(.sRGB) else { return }
        let r = UInt8(max(0, min(255, Int(c.redComponent * 255))))
        let g = UInt8(max(0, min(255, Int(c.greenComponent * 255))))
        let b = UInt8(max(0, min(255, Int(c.blueComponent * 255))))
        runAsync({ Keyboard.shared.setColor(r, g, b) }, done: { ok in
            if !ok { NSSound.beep() }
        })
    }

    @objc func offClicked(_ sender: Any?) {
        runAsync({ Keyboard.shared.off() }, done: { _ in })
    }

    @objc func refreshClicked(_ sender: Any?) {
        pollStatus()
    }
}

// ---------------------------------------------------------------- main

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
