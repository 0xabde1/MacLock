// MacLock — an i3lock-style screen locker for macOS.
// Mac and macOS are trademarks of Apple Inc.; MacLock is not affiliated with Apple.
//
// Full-screen shielding windows on every display, kiosk presentation options,
// keyboard/mouse captured by a HID event tap, password checked by OpenDirectory.
// A guardian process triggers the native macOS lock if maclock dies without a
// clean unlock, so a crash never leaves the session exposed.

import AppKit
import CoreImage
import Darwin
import IOKit
import IOKit.pwr_mgt
import LocalAuthentication
import OpenDirectory
import ScreenCaptureKit

// MARK: - Configuration

struct Config {
    var ui = "minimal"            // minimal (i3lock look) | clock
    var style = "color"           // color | blur | pixel | image | gif | gradient
    var gifPath: String?
    var gifLayout = "banner"      // banner (GIF on top, ring below) | center (ring around the GIF)
    var imagePath: String?
    var gifBackgroundPath: String?   // image drawn behind the GIF (the GIF needs transparency to show it)
    var background = "#000000"
    var accent = "#e6e6e6"
    var verifyColor: String?      // ring while checking the password
    var wrongColor: String?       // wrong password
    var warnColor: String?        // cooldown, erase, Caps Lock
    var label = ""                // "$USER" expands to the login name
    var font = "Menlo"
    var hybridMinutes = 30.0      // hand off to the native lock after N minutes (0 = never)
    var maxAttempts = 10          // wrong passwords before a cooldown
    var cooldownSeconds = 60.0
    var freezeSiri = true
    var touchID = true            // unlock with Touch ID (password always works too)
    // internal / dev
    var test = false
    var testSeconds = 10.0
    var preview: String?
    var previewState = "idle"
    var guardMode = false
    var setup = false
}

/// Small append-only log: ~/Library/Logs/maclock.log
func mlog(_ msg: String) {
    let url = URL(fileURLWithPath: expandPath("~/Library/Logs/maclock.log"))
    let line = "\(ISO8601DateFormatter().string(from: Date())) [\(getpid())] \(msg)\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); try? h.close() }
    else { try? line.data(using: .utf8)!.write(to: url) }
}

func expandPath(_ p: String) -> String { (p as NSString).expandingTildeInPath }

func applyOption(_ key: String, _ value: String, to c: inout Config) {
    switch key {
    case "ui": c.ui = value == "clock" ? "clock" : "minimal"
    case "style": c.style = value
    case "gif": c.gifPath = expandPath(value); c.style = "gif"
    case "gif_layout": c.gifLayout = value == "center" ? "center" : "banner"
    case "image": c.imagePath = expandPath(value); c.style = "image"
    case "gif_background": c.gifBackgroundPath = expandPath(value)
    case "background", "color": c.background = value
    case "accent": c.accent = value
    case "verify_color": c.verifyColor = value
    case "wrong_color": c.wrongColor = value
    case "warn_color": c.warnColor = value
    case "label": c.label = value
    case "font": c.font = value
    case "hybrid_minutes": c.hybridMinutes = Double(value) ?? c.hybridMinutes
    case "max_attempts": c.maxAttempts = max(1, Int(value) ?? c.maxAttempts)
    case "cooldown_seconds": c.cooldownSeconds = max(0, Double(value) ?? c.cooldownSeconds)
    case "freeze_siri": c.freezeSiri = ["1", "true", "yes", "on"].contains(value.lowercased())
    case "touch_id": c.touchID = ["1", "true", "yes", "on"].contains(value.lowercased())
    default: FileHandle.standardError.write("maclock: unknown config key '\(key)'\n".data(using: .utf8)!)
    }
}

/// `key = value` lines, `#` comments, optional double quotes.
func loadConfigFile(_ path: String, into c: inout Config) {
    guard let text = try? String(contentsOfFile: expandPath(path), encoding: .utf8) else { return }
    for raw in text.split(whereSeparator: \.isNewline) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
        let key = line[..<eq].trimmingCharacters(in: .whitespaces)
        var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\""), let end = value.dropFirst().firstIndex(of: "\"") {
            value = String(value[value.index(after: value.startIndex)..<end])
        } else if let hash = value.range(of: " #") {
            value = value[..<hash.lowerBound].trimmingCharacters(in: .whitespaces)
        }
        applyOption(key, value, to: &c)
    }
}

let usage = """
usage: maclock [options]

  --ui minimal|clock  minimal = classic i3lock indicator (default), clock = clock + date
  --style color|blur|pixel|image|gif|gradient   background (default: color)
  --image FILE        static background image (implies --style image)
  --gif FILE          animated GIF banner (implies --style gif)
  --gif-layout banner|center   GIF on top with the ring below, or centered inside the ring
  --color HEX         background color (default: #000000)
  --accent HEX        ring / text color
  --label TEXT        text under the ring ("$USER" for the login name)
  --hybrid-minutes N  hand off to the native macOS lock after N minutes (0 = never)
  --no-touch-id       password only
  --config FILE       config file (default: ~/.config/maclock/config)
  --setup             request Accessibility / Screen Recording permissions
  --test [--test-seconds N]   dry run: no kiosk, no event tap, auto-unlock
  --preview OUT.png [--preview-state idle|typing|verify|wrong|cooldown]
"""

func parseArgs() -> Config {
    var c = Config()
    let args = Array(CommandLine.arguments.dropFirst())
    var configPath = "~/.config/maclock/config"
    if let i = args.firstIndex(of: "--config"), i + 1 < args.count { configPath = args[i + 1] }
    if !args.contains("--guard") { loadConfigFile(configPath, into: &c) }

    var it = args.makeIterator()
    func next(_ flag: String) -> String {
        guard let v = it.next() else { FileHandle.standardError.write("maclock: \(flag) needs a value\n".data(using: .utf8)!); exit(2) }
        return v
    }
    while let a = it.next() {
        switch a {
        case "--config": _ = next(a)
        case "--ui": applyOption("ui", next(a), to: &c)
        case "--style": applyOption("style", next(a), to: &c)
        case "--gif": applyOption("gif", next(a), to: &c)
        case "--gif-layout": applyOption("gif_layout", next(a), to: &c)
        case "--image": applyOption("image", next(a), to: &c)
        case "--color": applyOption("background", next(a), to: &c)
        case "--accent": applyOption("accent", next(a), to: &c)
        case "--label": applyOption("label", next(a), to: &c)
        case "--hybrid-minutes": applyOption("hybrid_minutes", next(a), to: &c)
        case "--no-touch-id": c.touchID = false
        case "--test": c.test = true
        case "--test-seconds": c.testSeconds = Double(next(a)) ?? c.testSeconds
        case "--preview": c.preview = next(a)
        case "--preview-state": c.previewState = next(a)
        case "--guard": c.guardMode = true
        case "--setup": c.setup = true
        case "-h", "--help": print(usage); exit(0)
        case let f where f.hasPrefix("-Apple") || f.hasPrefix("-NS"): _ = it.next()   // AppKit defaults
        default:
            FileHandle.standardError.write("maclock: unknown argument \(a)\n\n\(usage)\n".data(using: .utf8)!)
            exit(2)
        }
    }
    if c.label == "$USER" { c.label = NSUserName() }
    return c
}

// MARK: - Theme

func color(hex: String, fallback: NSColor) -> NSColor {
    var h = hex.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("#") { h.removeFirst() }
    guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return fallback }
    let hasAlpha = h.count == 8
    let r = CGFloat((v >> (hasAlpha ? 24 : 16)) & 0xff) / 255
    let g = CGFloat((v >> (hasAlpha ? 16 : 8)) & 0xff) / 255
    let b = CGFloat((v >> (hasAlpha ? 8 : 0)) & 0xff) / 255
    let a = hasAlpha ? CGFloat(v & 0xff) / 255 : 1
    return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
}

struct Theme {
    var accent = NSColor.white
    var background = NSColor.black
    var verify = NSColor(srgbRed: 0.35, green: 0.75, blue: 1, alpha: 1)
    var wrong = NSColor(srgbRed: 1, green: 0.33, blue: 0.38, alpha: 1)
    var warn = NSColor(srgbRed: 1, green: 0.62, blue: 0.25, alpha: 1)
    var customVerify = false, customWrong = false
    var font = "Menlo"
    var minimal = true
    var gifCenter = false
    var lightBackground = true   // solid light color: black indicator text
}
var theme = Theme()

// MARK: - Native lock (safety net)

@discardableResult
func run(_ exe: String, _ args: [String]) -> Int32 {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: exe)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return -1 }
    p.waitUntilExit()
    return p.terminationStatus
}

/// Locks the session with the native macOS lock screen. Never sleeps the machine or the display.
func systemLock() {
    let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
    if let h = dlopen(path, RTLD_NOW), let sym = dlsym(h, "SACLockScreenImmediate") {
        typealias Fn = @convention(c) () -> Int32
        _ = unsafeBitCast(sym, to: Fn.self)()
        return
    }
    // Fallback: the Ctrl+Cmd+Q system shortcut.
    run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to keystroke \"q\" using {control down, command down}"])
}

func isSessionLocked() -> Bool {
    guard let d = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (d["CGSSessionScreenIsLocked"] as? Bool) == true || (d["CGSSessionScreenIsLocked"] as? Int) == 1
}

/// Siri: the user's Siri processes are frozen (SIGSTOP) while locked and resumed (SIGCONT) afterwards.
let siriProcesses = ["corespeechd", "assistantd", "Siri", "Siri AI", "siriactionsd", "SiriNCService"]
func signalSiri(_ sig: String) {
    let uid = String(getuid())
    for name in siriProcesses { run("/usr/bin/pkill", ["-\(sig)", "-U", uid, "-x", name]) }
}

/// Guardian mode: reads stdin until EOF. "OK" => clean exit; anything else
/// (parent killed or crashed) => native lock.
func runGuard() -> Never {
    signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN); signal(SIGHUP, SIG_IGN)
    let data = FileHandle.standardInput.readDataToEndOfFile()
    signalSiri("CONT")   // Siri is never left frozen
    if String(data: data, encoding: .utf8)?.contains("OK") == true { exit(0) }
    systemLock()
    exit(1)
}

final class Guardian {
    private var proc: Process?
    private var pipe: Pipe?

    func start() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0])
        p.arguments = ["--guard"]
        let pi = Pipe()
        p.standardInput = pi
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); proc = p; pipe = pi } catch {
            NSLog("maclock: cannot start guardian: \(error)")
        }
    }

    func release() {
        guard let pi = pipe else { return }
        pi.fileHandleForWriting.write("OK\n".data(using: .utf8)!)
        try? pi.fileHandleForWriting.close()
        proc?.waitUntilExit()
    }
}

// MARK: - Password

func checkPassword(_ pw: String) -> Bool {
    do {
        let node = try ODNode(session: ODSession.default(), type: ODNodeType(kODNodeTypeAuthentication))
        let rec = try node.record(withRecordType: kODRecordTypeUsers, name: NSUserName(), attributes: nil)
        try rec.verifyPassword(pw)
        return true
    } catch {
        return false
    }
}

// MARK: - Backgrounds

let ciContext = CIContext(options: [.useSoftwareRenderer: false])

func captureScreens() async -> [CGDirectDisplayID: CGImage] {
    guard CGPreflightScreenCaptureAccess() else { return [:] }
    var out: [CGDirectDisplayID: CGImage] = [:]
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        for d in content.displays {
            let scale = NSScreen.screens.first { $0.displayID == d.displayID }?.backingScaleFactor ?? 2
            let f = SCContentFilter(display: d, excludingWindows: [])
            let cfg = SCStreamConfiguration()
            cfg.width = Int(CGFloat(d.width) * scale)
            cfg.height = Int(CGFloat(d.height) * scale)
            cfg.showsCursor = false
            out[d.displayID] = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: cfg)
        }
    } catch {
        NSLog("maclock: screen capture failed: \(error)")
    }
    return out
}

func stylize(_ img: CGImage, style: String) -> CGImage? {
    var ci = CIImage(cgImage: img)
    let ext = ci.extent
    if style == "blur" {
        ci = ci.clampedToExtent().applyingGaussianBlur(sigma: 28).cropped(to: ext)
    } else {
        let px = max(ext.width, ext.height) / 110
        ci = ci.applyingFilter("CIPixellate", parameters: [
            kCIInputScaleKey: px,
            kCIInputCenterKey: CIVector(x: ext.midX, y: ext.midY),
        ]).cropped(to: ext)
    }
    ci = ci.applyingFilter("CIColorControls", parameters: [
        kCIInputBrightnessKey: -0.18,
        kCIInputSaturationKey: 0.55,
        kCIInputContrastKey: 0.9,
    ])
    return ciContext.createCGImage(ci, from: ext)
}

func loadImage(_ path: String?) -> CGImage? {
    guard let path, let img = NSImage(contentsOfFile: path) else { return nil }
    var r = CGRect(origin: .zero, size: img.size)
    return img.cgImage(forProposedRect: &r, context: nil, hints: nil)
}

/// Diagonal gradient from the background color toward the accent color.
func gradientImage(size: CGSize) -> CGImage? {
    let w = max(1, Int(size.width)), h = max(1, Int(size.height))
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let a = theme.background.usingColorSpace(.sRGB) ?? .black
    let b = theme.accent.usingColorSpace(.sRGB) ?? .white
    let mix = NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * 0.35,
                      green: a.greenComponent + (b.greenComponent - a.greenComponent) * 0.35,
                      blue: a.blueComponent + (b.blueComponent - a.blueComponent) * 0.35, alpha: 1)
    guard let g = CGGradient(colorsSpace: cs, colors: [a.cgColor, a.cgColor, mix.cgColor] as CFArray,
                             locations: [0, 0.25, 1]) else { return nil }
    ctx.drawLinearGradient(g, start: CGPoint(x: 0, y: CGFloat(h)), end: CGPoint(x: CGFloat(w), y: 0), options: [])
    return ctx.makeImage()
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

// MARK: - Animated GIF

struct GifFrames { var frames: [CGImage]; var delays: [Double] }

func loadGif(_ path: String?) -> GifFrames? {
    guard let path, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    var g = GifFrames(frames: [], delays: [])
    for i in 0..<CGImageSourceGetCount(src) {
        guard let img = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
        let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
        let gp = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let d = (gp?[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gp?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        g.frames.append(img); g.delays.append(max(d, 0.02))
    }
    return g.frames.isEmpty ? nil : g
}

/// Banner in the upper middle, full width (at most 70 % of the height).
func bannerRect(in b: CGRect, img: CGSize) -> CGRect {
    if theme.gifCenter {   // centered, half the screen height
        var s = b.height * 0.5 / img.height
        if img.width * s > b.width * 0.9 { s = b.width * 0.9 / img.width }
        let w = img.width * s, h = img.height * s
        return CGRect(x: b.midX - w / 2, y: b.midY - h / 2, width: w, height: h)
    }
    var s = b.width / img.width
    if img.height * s > b.height * 0.7 { s = b.height * 0.7 / img.height }
    let w = img.width * s, h = img.height * s
    return CGRect(x: b.midX - w / 2, y: b.midY - h / 2 + b.height * 0.12, width: w, height: h)
}

final class GifView: NSView {
    let gif: GifFrames
    private var idx = 0
    private var timer: Timer?

    init(frame: NSRect, gif: GifFrames) {
        self.gif = gif
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.magnificationFilter = .nearest
        layer?.contents = gif.frames[0]
        schedule()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func schedule() {
        let t = Timer(timeInterval: gif.delays[idx], repeats: false) { [weak self] _ in
            guard let self else { return }
            self.idx = (self.idx + 1) % self.gif.frames.count
            CATransaction.begin(); CATransaction.setDisableActions(true)
            self.layer?.contents = self.gif.frames[self.idx]
            CATransaction.commit()
            self.schedule()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

// MARK: - Lock view

enum LockState { case idle, verify, wrong, cooldown }
enum TouchIDState { case off, listening, failed, success }

final class LockView: NSView {
    var background: CGImage?
    var nearest = false
    var showRing = true
    var gifLayout = false     // ring below the banner
    var transparent = false   // background drawn by another view
    var state: LockState = .idle { didSet { needsDisplay = true } }
    var highlight: (angle: CGFloat, erase: Bool, until: Date)?
    var capsOn = false { didSet { needsDisplay = true } }
    var shake: CGFloat = 0 { didSet { needsDisplay = true } }
    var label = ""
    var cooldownUntil: Date?
    var gifSize: CGSize?
    var touchID: TouchIDState = .off { didSet { needsDisplay = true } }
    var inputCount = 0 { didSet { needsDisplay = true } }

    var accent: NSColor { theme.accent }
    var bg: NSColor { theme.background }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    var centered: Bool { gifLayout && theme.gifCenter }

    /// Ring center and radius: around the GIF when centered, otherwise the usual spots.
    func ringGeometry(defaultRadius: CGFloat) -> (CGPoint, CGFloat) {
        if centered {
            let size = gifSize ?? background.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 2, height: 1)
            let rect = bannerRect(in: bounds, img: size)
            return (CGPoint(x: bounds.midX + shake, y: bounds.midY), rect.height * 0.57)
        }
        return (CGPoint(x: bounds.midX + shake, y: gifLayout ? bounds.midY - bounds.height * 0.27 : bounds.midY), defaultRadius)
    }

    override func draw(_ dirty: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if !transparent { bg.setFill(); bounds.fill() }

        if let img = background, gifLayout {
            ctx.interpolationQuality = .none
            ctx.draw(img, in: bannerRect(in: bounds, img: CGSize(width: img.width, height: img.height)))
        } else if let img = background {
            ctx.interpolationQuality = nearest ? .none : .high
            let iw = CGFloat(img.width), ih = CGFloat(img.height)
            let s = nearest ? min(bounds.width / iw, bounds.height / ih) : max(bounds.width / iw, bounds.height / ih)
            let w = iw * s, h = ih * s
            ctx.draw(img, in: CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h))
        }
        guard showRing else { return }
        if theme.minimal { drawMinimal(ctx); return }

        let (c, r) = ringGeometry(defaultRadius: gifLayout ? 84 : 104)
        let lw: CGFloat = centered ? 10 : gifLayout ? 10 : 12
        let big: CGFloat = centered ? 46 : gifLayout ? 30 : 38

        if !centered {   // centered: the GIF shows through the ring
            ctx.setFillColor(bg.withAlphaComponent(0.82).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        }

        let ringColor: NSColor = {
            switch state {
            case .idle: return accent.withAlphaComponent(0.45)
            case .verify: return theme.verify
            case .wrong: return theme.wrong
            case .cooldown: return theme.warn
            }
        }()
        ctx.setLineWidth(lw)
        ctx.setStrokeColor(ringColor.cgColor)
        ctx.strokeEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))

        // keypress segment (i3lock-color style)
        if state == .idle, let h = highlight, h.until > Date() {
            ctx.setStrokeColor((h.erase ? theme.warn : accent).cgColor)
            ctx.setLineCap(.butt)
            ctx.addArc(center: c, radius: r, startAngle: h.angle, endAngle: h.angle + .pi / 3.2, clockwise: false)
            ctx.strokePath()
        }

        ctx.setStrokeColor(bg.cgColor); ctx.setLineWidth(2)
        ctx.strokeEllipse(in: CGRect(x: c.x - r - lw / 2, y: c.y - r - lw / 2, width: 2 * r + lw, height: 2 * r + lw))
        ctx.strokeEllipse(in: CGRect(x: c.x - r + lw / 2, y: c.y - r + lw / 2, width: 2 * r - lw, height: 2 * r - lw))

        let now = Date()
        let tf = DateFormatter(); tf.locale = .current; tf.setLocalizedDateFormatFromTemplate("HHmm")
        let df = DateFormatter(); df.locale = .current; df.setLocalizedDateFormatFromTemplate("EEEdMMM")
        let main: String, sub: String
        switch state {
        case .idle: main = tf.string(from: now); sub = df.string(from: now)
        case .verify: main = "…"; sub = "verifying"
        case .wrong: main = "nope"; sub = "try again"
        case .cooldown:
            let left = max(0, Int(ceil((cooldownUntil ?? now).timeIntervalSince(now))))
            main = String(format: "%d:%02d", left / 60, left % 60); sub = "too many tries"
        }
        // centered: clock / status at the top of the screen; otherwise inside the ring
        let top = CGPoint(x: bounds.midX, y: centered ? bounds.maxY - bounds.height * 0.13 : c.y + 6)
        drawText(main, size: big, bold: true, color: (state == .wrong || state == .cooldown) ? ringColor : accent, at: top)
        drawText(sub, size: centered ? 15 : 13, bold: false, color: accent.withAlphaComponent(0.7),
                 at: CGPoint(x: top.x, y: top.y - (centered ? 44 : 36)))

        var y = c.y - r - (centered ? 34 : 40)
        if !label.isEmpty {
            drawText(label, size: 15, bold: true, color: accent, at: CGPoint(x: c.x, y: y), pill: true)
            y -= 32
        }
        if capsOn {
            drawText("CAPS LOCK", size: 12, bold: true, color: theme.warn, at: CGPoint(x: c.x, y: y), pill: true)
            y -= 32
        }
        if touchID != .off && state != .cooldown && !theme.minimal {
            drawTouchID(at: centered ? CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.11) : CGPoint(x: c.x, y: y - 6))
        }
    }

    /// Classic i3lock unlock indicator: hidden at rest, shown while typing / verifying / wrong.
    private func drawMinimal(_ ctx: CGContext) {
        func rgb(_ r: Int, _ g: Int, _ b: Int, _ a: CGFloat = 1) -> CGColor {
            NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a).cgColor
        }
        let typing = highlight.map { $0.until > Date() } ?? false
        guard inputCount > 0 || state != .idle || typing else { return }

        let (c, r) = ringGeometry(defaultRadius: 90)
        let lw: CGFloat = 10
        let bad = state == .wrong || state == .cooldown
        var inner = state == .verify ? rgb(0, 114, 255, 0.75) : bad ? rgb(250, 0, 0, 0.75) : rgb(0, 0, 0, 0.75)
        var ring = state == .verify ? rgb(51, 0, 250) : bad ? rgb(125, 51, 0) : rgb(51, 125, 0)
        if state == .verify && theme.customVerify { ring = theme.verify.cgColor; inner = theme.verify.withAlphaComponent(0.6).cgColor }
        if bad && theme.customWrong { ring = theme.wrong.cgColor; inner = theme.wrong.withAlphaComponent(0.6).cgColor }
        let circle = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)

        if !centered { ctx.setFillColor(inner); ctx.fillEllipse(in: circle) }
        ctx.setLineWidth(lw); ctx.setStrokeColor(ring); ctx.strokeEllipse(in: circle)

        if state == .idle, let h = highlight, h.until > Date() {
            let end = h.angle + .pi / 3
            ctx.setStrokeColor(h.erase ? rgb(219, 51, 0) : rgb(51, 219, 0))
            ctx.setLineCap(.butt)
            ctx.addArc(center: c, radius: r, startAngle: h.angle, endAngle: end, clockwise: false)
            ctx.strokePath()
            ctx.setStrokeColor(rgb(0, 0, 0)); ctx.setLineWidth(2)
            for a in [h.angle, end] {   // black separators at both ends
                ctx.move(to: CGPoint(x: c.x + (r - lw / 2) * cos(a), y: c.y + (r - lw / 2) * sin(a)))
                ctx.addLine(to: CGPoint(x: c.x + (r + lw / 2) * cos(a), y: c.y + (r + lw / 2) * sin(a)))
            }
            ctx.strokePath()
        }
        ctx.setStrokeColor(rgb(0, 0, 0)); ctx.setLineWidth(1)
        ctx.strokeEllipse(in: circle.insetBy(dx: -lw / 2, dy: -lw / 2))
        ctx.strokeEllipse(in: circle.insetBy(dx: lw / 2, dy: lw / 2))

        var text: String?
        switch state {
        case .verify: text = "verifying…"
        case .wrong: text = "wrong!"
        case .cooldown:
            let left = max(0, Int(ceil((cooldownUntil ?? Date()).timeIntervalSinceNow)))
            text = String(format: "wait %d:%02d", left / 60, left % 60)
        case .idle: break
        }
        // Black text on light backgrounds (like i3lock's default), white on dark ones.
        let white: NSColor = theme.lightBackground ? .black : .white
        if let text {
            let str = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: white])
            let sz = str.size()
            let ty = centered ? c.y - r - 40 : c.y   // centered: below the ring, the GIF stays visible
            str.draw(at: CGPoint(x: c.x - sz.width / 2, y: ty - sz.height / 2))
        }
        if capsOn {
            let str = NSAttributedString(string: "Caps Lock", attributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: white])
            let sz = str.size(); str.draw(at: CGPoint(x: c.x - sz.width / 2, y: c.y - sz.height / 2 - (text == nil ? 0 : 28)))
        }
    }

    /// Fingerprint icon + caption: listening (pulsing), failed (red), success (green).
    private func drawTouchID(at p: CGPoint) {
        let success = NSColor(srgbRed: 0.36, green: 0.9, blue: 0.5, alpha: 1)
        let (tint, caption): (NSColor, String) = {
            switch touchID {
            case .failed: return (theme.wrong, "not recognized")
            case .success: return (success, "ok")
            default:
                let pulse = 0.5 + 0.4 * sin(Date().timeIntervalSinceReferenceDate * 3)
                return (accent.withAlphaComponent(pulse), "touch id")
            }
        }()
        let rect = CGRect(x: p.x - 26, y: p.y - 26, width: 52, height: 52)
        bg.withAlphaComponent(0.85).setFill()
        NSBezierPath(ovalIn: rect).fill()
        if let sym = NSImage(systemSymbolName: "touchid", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 30, weight: .regular).applying(.init(paletteColors: [tint]))) {
            let s = sym.size
            sym.draw(in: CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height))
        }
        drawText(caption, size: 11, bold: false, color: tint == theme.wrong || tint == success ? tint : accent.withAlphaComponent(0.6),
                 at: CGPoint(x: p.x, y: p.y - 42), pill: true)
    }

    private func drawText(_ s: String, size: CGFloat, bold: Bool, color: NSColor, at p: CGPoint, pill: Bool = false) {
        var font = NSFont(name: theme.font, size: size) ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        if bold { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
        let str = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
        let sz = str.size()
        if pill {
            let rect = CGRect(x: p.x - sz.width / 2 - 12, y: p.y - sz.height / 2 - 5, width: sz.width + 24, height: sz.height + 10)
            bg.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        }
        str.draw(at: CGPoint(x: p.x - sz.width / 2, y: p.y - sz.height / 2))
    }

    // Fallback input path when the event tap is not installed (--test).
    override func keyDown(with e: NSEvent) { Locker.shared.handle(e) }
    override func flagsChanged(with e: NSEvent) { capsOn = e.modifierFlags.contains(.capsLock) }
}

final class LockWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

// MARK: - Locker

final class Locker: NSObject {
    static let shared = Locker()
    var cfg = Config()
    var windows: [LockWindow] = []
    var views: [LockView] = []
    var mainView: LockView?
    var captures: [CGDirectDisplayID: CGImage] = [:]
    var buffer: [Character] = []
    var busy = false
    var tap: CFMachPort?
    let guardian = Guardian()
    var clock: Timer?
    var gif: GifFrames?
    var gifBackground: CGImage?
    var failures = 0
    var siriFrozen = false
    var finishing = false
    var carriedState: (LockState, Date?)?
    var laContext: LAContext?
    var pulseTimer: Timer?

    /// Touch ID runs for the whole lock, alongside the password. The system prompt may sit
    /// under the shield: the sensor still works. Gives up on lockout / no sensor (password only).
    func startTouchID() {
        guard cfg.touchID, !finishing else { return }
        let ctx = LAContext()
        ctx.localizedFallbackTitle = ""
        var err: NSError?
        guard ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) else {
            mlog("touchid unavailable: \(err?.code ?? 0) \(err?.localizedDescription ?? "")")
            mainView?.touchID = .off
            return
        }
        laContext = ctx
        mainView?.touchID = .listening
        mlog("touchid evaluating")
        ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "unlock maclock") { ok, error in
            DispatchQueue.main.async {
                guard !self.finishing else { return }
                mlog("touchid result ok=\(ok) err=\((error as NSError?)?.code ?? 0) \(error?.localizedDescription ?? "")")
                if ok {
                    self.mainView?.touchID = .success
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.finish() }
                    return
                }
                let code = (error as? LAError)?.code
                switch code {
                case .biometryLockout, .biometryNotAvailable, .biometryNotEnrolled, .appCancel:
                    self.mainView?.touchID = .off
                case .authenticationFailed:   // finger not recognized
                    self.mainView?.touchID = .failed
                    if self.mainView?.state == .idle {
                        self.mainView?.state = .wrong
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                            if self.mainView?.state == .wrong { self.mainView?.state = .idle }
                        }
                    }
                    self.shakeRing()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { self.startTouchID() }
                default:   // cancelled, focus lost: listen again
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.startTouchID() }
                }
            }
        }
    }

    func lock() {
        // Without Accessibility there is no event tap and global hotkeys would still
        // fire behind the lock: use the native macOS lock instead.
        // A trigger right after an unlock (repeated hotkey, finger still on the sensor) is ignored.
        let stamp = expandPath("~/Library/Caches/maclock.last-unlock")
        if !cfg.test, let attrs = try? FileManager.default.attributesOfItem(atPath: stamp),
           let t = attrs[.modificationDate] as? Date, Date().timeIntervalSince(t) < 3 {
            mlog("ignored relaunch \(String(format: "%.1f", Date().timeIntervalSince(t)))s after unlock, args=\(CommandLine.arguments.dropFirst())")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { exit(0) }   // let the launch probe log first
            return
        }
        mlog("lock style=\(cfg.style) test=\(cfg.test) ax=\(AXIsProcessTrusted())")
        if !cfg.test && !AXIsProcessTrusted() {
            NSLog("maclock: Accessibility not granted, using the native lock")
            systemLock()
            exit(3)
        }
        if !cfg.test { guardian.start() }
        if cfg.freezeSiri { signalSiri("STOP"); siriFrozen = true }

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        Task { @MainActor in
            if cfg.style == "gif" { gif = loadGif(cfg.gifPath); gifBackground = loadImage(cfg.gifBackgroundPath) }
            if cfg.style == "blur" || cfg.style == "pixel" { captures = await captureScreens() }
            buildWindows()
            if !cfg.test {
                enterKiosk()
                if !installTap() { handOffToNativeLock("event tap unavailable"); return }
            }
            NSCursor.hide()
            startTouchID()
            let pulse = Timer(timeInterval: 1.0 / 15, repeats: true) { [weak self] _ in
                if let v = self?.mainView, v.touchID == .listening { v.needsDisplay = true }
            }
            RunLoop.main.add(pulse, forMode: .common)
            pulseTimer = pulse
            clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self else { return }
                // Native lock is up (lid, FileVault, Ctrl+Cmd+Q, hybrid): maclock is redundant.
                if isSessionLocked() { self.finish(); return }
                self.mainView?.needsDisplay = true
                self.keepFront()
            }
            NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                                   name: NSApplication.didChangeScreenParametersNotification, object: nil)
            registerPowerEvents()
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(didWake),
                                                              name: NSWorkspace.didWakeNotification, object: nil)
            if cfg.hybridMinutes > 0 && !cfg.test {
                DispatchQueue.main.asyncAfter(deadline: .now() + cfg.hybridMinutes * 60) {
                    self.handOffToNativeLock("hybrid timeout")
                }
            }
            if cfg.test {
                DispatchQueue.main.asyncAfter(deadline: .now() + cfg.testSeconds) { self.finish() }
            }
        }
    }

    func makeBackground(for screen: NSScreen) -> (CGImage?, Bool) {
        switch cfg.style {
        case "gradient":
            return (gradientImage(size: CGSize(width: screen.frame.width * screen.backingScaleFactor,
                                               height: screen.frame.height * screen.backingScaleFactor)), false)
        case "image": return (loadImage(cfg.imagePath), false)
        case "blur", "pixel":
            if let img = captures[screen.displayID], let s = stylize(img, style: cfg.style) { return (s, false) }
            return (nil, false)   // no Screen Recording permission: plain color
        default: return (nil, false)
        }
    }

    func buildWindows() {
        let old = windows   // removed only after the new ones are up: no visible gap
        windows = []; views = []; mainView = nil
        let level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        for screen in NSScreen.screens {
            let w = LockWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false, screen: screen)
            w.setFrame(screen.frame, display: false)
            w.level = cfg.test ? .screenSaver : level
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
            w.isOpaque = true
            w.backgroundColor = theme.background
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            let full = CGRect(origin: .zero, size: screen.frame.size)
            let v = LockView(frame: full)
            v.label = cfg.label
            v.showRing = screen == NSScreen.main
            if let gif {
                let container = NSView(frame: full)
                container.wantsLayer = true
                container.layer?.backgroundColor = theme.background.cgColor
                if let gifBackground {   // scaled to fill, under the GIF
                    let back = NSView(frame: full)
                    back.wantsLayer = true
                    back.layer?.contentsGravity = .resizeAspectFill
                    back.layer?.minificationFilter = .trilinear
                    back.layer?.contents = gifBackground
                    container.addSubview(back)
                }
                let f0 = gif.frames[0]
                container.addSubview(GifView(frame: bannerRect(in: full, img: CGSize(width: f0.width, height: f0.height)), gif: gif))
                v.transparent = true; v.gifLayout = true; v.gifSize = CGSize(width: f0.width, height: f0.height)
                container.addSubview(v)
                w.contentView = container
            } else {
                (v.background, v.nearest) = makeBackground(for: screen)
                w.contentView = v
            }
            w.makeKeyAndOrderFront(nil)
            if screen == NSScreen.main { mainView = v; w.makeFirstResponder(v) }
            windows.append(w)
            views.append(v)
        }
        if mainView == nil, let w = windows.first, let v = views.first {
            v.showRing = true; mainView = v; w.makeKeyAndOrderFront(nil); w.makeFirstResponder(v)
        }
        mainView?.capsOn = NSEvent.modifierFlags.contains(.capsLock)
        if let st = carriedState { mainView?.state = st.0; mainView?.cooldownUntil = st.1 }
        if laContext != nil, let v = mainView, v.touchID == .off { v.touchID = .listening }
        old.forEach { $0.orderOut(nil) }
    }

    @objc func screensChanged() {
        guard !finishing else { return }   // unlocking: restoring the Dock/menu bar also fires this
        carriedState = mainView.map { ($0.state, $0.cooldownUntil) }
        buildWindows()
    }

    @objc func didWake() { if isSessionLocked() { finish() } }

    // Sleep: IOKit gives time to put the native lock up before sleeping.
    // maclock never vetoes sleep and never causes it.
    var rootPort: io_connect_t = 0
    var notifier: io_object_t = 0
    var notifyPort: IONotificationPortRef?

    func registerPowerEvents() {
        rootPort = IORegisterForSystemPower(nil, &notifyPort, powerCallback, &notifier)
        guard rootPort != 0, let notifyPort else { NSLog("maclock: IORegisterForSystemPower failed"); return }
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(notifyPort).takeUnretainedValue(), .commonModes)
    }

    func prepareForSleep(_ argument: Int) {
        if !finishing {
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            systemLock()
            let deadline = Date().addingTimeInterval(3)
            while !isSessionLocked() && Date() < deadline { usleep(50_000) }
        }
        IOAllowPowerChange(rootPort, argument)
        if isSessionLocked() { finish() }
        else if let tap, !finishing { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Puts the native macOS lock on top, waits for it, then exits cleanly.
    /// If it does not come up, maclock stays (the session is never exposed).
    func handOffToNativeLock(_ why: String) {
        guard !finishing else { return }
        mlog("handoff: \(why)")
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        systemLock()
        let deadline = Date().addingTimeInterval(4)
        func check() {
            if isSessionLocked() { self.finish(); return }
            if Date() < deadline { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { check() }; return }
            NSLog("maclock: native lock not confirmed, staying up")
            if let tap = self.tap { CGEvent.tapEnable(tap: tap, enable: true) }
        }
        check()
    }

    func keepFront() {
        guard !finishing else { return }
        // While Touch ID is listening, its system prompt must keep focus or the sensor is ignored.
        // Input still flows through the event tap and the shield stays on top.
        let touchIDListening = laContext != nil && mainView?.touchID == .listening
        if !NSApp.isActive && !touchIDListening { NSApp.activate(ignoringOtherApps: true) }
        windows.forEach { $0.orderFrontRegardless() }
    }

    func enterKiosk() {
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching, .disableForceQuit,
                                     .disableSessionTermination, .disableHideApplication, .disableAppleMenu]
    }

    /// HID event tap: swallows every key and click before other apps (window managers, global hotkeys).
    func installTap() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        var mask: CGEventMask = 0
        for t: CGEventType in [.keyDown, .keyUp, .flagsChanged, .leftMouseDown, .leftMouseUp, .rightMouseDown,
                               .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel,
                               .leftMouseDragged, .rightMouseDragged, .otherMouseDragged] {
            mask |= CGEventMask(1) << t.rawValue
        }
        mask |= CGEventMask(1) << 29   // gestures (NSEventTypeGesture)
        mask |= CGEventMask(1) << 14   // NX_SYSDEFINED (media, brightness keys)
        tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: mask, callback: tapCallback, userInfo: nil)
        guard let tap else { NSLog("maclock: event tap refused"); return false }
        let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func handle(_ e: NSEvent) {
        guard e.type == .keyDown, !busy else { return }
        if mainView?.state == .cooldown { buffer.removeAll(); return }
        if mainView?.state == .wrong { mainView?.state = .idle }
        defer { mainView?.inputCount = buffer.count }
        switch e.keyCode {
        case 36, 76: submit()                                                       // Return
        case 51: if !buffer.isEmpty { buffer.removeLast(); flash(erase: true) }    // Backspace
        case 53: buffer.removeAll(); flash(erase: true)                            // Escape
        default:
            if e.modifierFlags.contains(.control), e.charactersIgnoringModifiers == "u" {
                buffer.removeAll(); flash(erase: true); return
            }
            if e.modifierFlags.contains(.command) { return }
            guard let s = e.characters, !s.isEmpty,
                  s.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return }
            buffer.append(contentsOf: s); flash(erase: false)
        }
    }

    func flash(erase: Bool) {
        guard let v = mainView else { return }
        v.highlight = (CGFloat.random(in: 0..<(2 * .pi)), erase, Date().addingTimeInterval(0.45))
        v.needsDisplay = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.46) { v.needsDisplay = true }
    }

    func submit() {
        guard !buffer.isEmpty else { return }
        let pw = String(buffer)
        buffer.removeAll()
        mainView?.inputCount = 0
        busy = true
        mainView?.state = .verify
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = checkPassword(pw)
            DispatchQueue.main.async {
                self.busy = false
                if ok { self.finish() } else { self.wrong() }
            }
        }
    }

    func wrong() {
        failures += 1
        if failures >= cfg.maxAttempts && cfg.cooldownSeconds > 0 {
            failures = 0
            mainView?.cooldownUntil = Date().addingTimeInterval(cfg.cooldownSeconds)
            mainView?.state = .cooldown
            DispatchQueue.main.asyncAfter(deadline: .now() + cfg.cooldownSeconds) {
                if self.mainView?.state == .cooldown { self.mainView?.state = .idle }
            }
            return
        }
        mainView?.state = .wrong
        shakeRing()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
            if self.mainView?.state == .wrong { self.mainView?.state = .idle }
        }
    }

    func shakeRing() {
        let steps: [CGFloat] = [18, -16, 12, -9, 5, -2, 0]
        for (i, s) in steps.enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04 * Double(i)) { self.mainView?.shake = s }
        }
    }

    func finish() {
        guard !finishing else { return }
        finishing = true
        // Stop timers first: waitUntilExit() below spins the run loop, and keepFront()
        // would bring the windows back for a moment.
        clock?.invalidate(); pulseTimer?.invalidate()
        laContext?.invalidate()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        windows.forEach { $0.orderOut(nil) }   // hide first: the rest takes a moment
        NSApp.presentationOptions = []
        NSCursor.unhide()
        if siriFrozen { signalSiri("CONT"); siriFrozen = false }
        guardian.release()
        if !cfg.test { FileManager.default.createFile(atPath: expandPath("~/Library/Caches/maclock.last-unlock"), contents: nil) }
        mlog("unlocked")
        exit(0)
    }
}

private let kMsgCanSystemSleep: UInt32 = 0xE000_0270
private let kMsgSystemWillSleep: UInt32 = 0xE000_0280

private func powerCallback(refcon: UnsafeMutableRawPointer?, service: io_service_t,
                           messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
    let arg = Int(bitPattern: messageArgument)
    let L = Locker.shared
    switch messageType {
    case kMsgCanSystemSleep: IOAllowPowerChange(L.rootPort, arg)   // never veto
    case kMsgSystemWillSleep: L.prepareForSleep(arg)
    default: break
    }
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                         refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    let L = Locker.shared
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
        if let t = L.tap, !L.finishing { CGEvent.tapEnable(tap: t, enable: true) }
        return nil
    case .keyDown:
        if let e = NSEvent(cgEvent: event) { L.handle(e) }
    case .flagsChanged:
        L.mainView?.capsOn = event.flags.contains(.maskAlphaShift)
    default: break
    }
    return nil   // everything is swallowed
}

// MARK: - PNG preview (docs / tests)

func renderPreview(_ cfg: Config, to path: String) -> Never {
    let size = NSScreen.main?.frame.size ?? CGSize(width: 1512, height: 982)
    let v = LockView(frame: CGRect(origin: .zero, size: size))
    v.label = cfg.label
    switch cfg.style {
    case "gif":
        if let g = loadGif(cfg.gifPath) { v.background = g.frames[0]; v.gifLayout = true }
    case "gradient":
        v.background = gradientImage(size: CGSize(width: size.width * 2, height: size.height * 2))
    case "image":
        v.background = loadImage(cfg.imagePath)
    case "blur", "pixel":
        let sem = DispatchSemaphore(value: 0)
        var caps: [CGDirectDisplayID: CGImage] = [:]
        Task { caps = await captureScreens(); sem.signal() }
        sem.wait()
        if let s = NSScreen.main, let img = caps[s.displayID] { v.background = stylize(img, style: cfg.style) }
    default: break
    }
    switch cfg.previewState {
    case "typing": v.highlight = (0.6, false, Date().addingTimeInterval(60)); v.inputCount = 3
    case "typing2": v.highlight = (2.5, false, Date().addingTimeInterval(60)); v.inputCount = 4
    case "typing3": v.highlight = (4.3, false, Date().addingTimeInterval(60)); v.inputCount = 5
    case "erase": v.highlight = (1.4, true, Date().addingTimeInterval(60)); v.inputCount = 4
    case "verify": v.state = .verify
    case "wrong": v.state = .wrong
    case "cooldown": v.cooldownUntil = Date().addingTimeInterval(42); v.state = .cooldown
    case "touchid": v.touchID = .listening
    case "touchid-failed": v.touchID = .failed
    case "touchid-ok": v.touchID = .success
    default: break
    }
    guard let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { exit(1) }
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    exit(0)
}

// MARK: - Main

let cfg = parseArgs()
if cfg.guardMode { runGuard() }

theme.accent = color(hex: cfg.accent, fallback: .white)
theme.background = color(hex: cfg.background, fallback: .black)
theme.font = cfg.font
if let v = cfg.verifyColor { theme.verify = color(hex: v, fallback: theme.verify); theme.customVerify = true }
if let v = cfg.wrongColor { theme.wrong = color(hex: v, fallback: theme.wrong); theme.customWrong = true }
if let v = cfg.warnColor { theme.warn = color(hex: v, fallback: theme.warn) }
theme.minimal = cfg.ui != "clock"
theme.gifCenter = cfg.gifLayout == "center"
if let b = theme.background.usingColorSpace(.sRGB) {
    let luma = 0.2126 * b.redComponent + 0.7152 * b.greenComponent + 0.0722 * b.blueComponent
    // Only a solid color is actually visible behind the ring; images and screenshots get white text.
    theme.lightBackground = cfg.style == "color" && luma > 0.5
}

if cfg.setup {
    // Ask for permissions outside of a lock (prompts would be hidden under the shield).
    let ax = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    let sc = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
    print("Accessibility: \(ax ? "ok" : "grant it in System Settings > Privacy & Security")")
    print("Screen Recording: \(sc ? "ok" : "optional, only for --style blur|pixel")")
    exit(0)
}

let app = NSApplication.shared
if let p = cfg.preview { renderPreview(cfg, to: p) }

// Single instance.
let me = Bundle.main.bundleIdentifier ?? "dev.0xabde1.maclock"
if NSRunningApplication.runningApplications(withBundleIdentifier: me).count > 1 { exit(0) }

Locker.shared.cfg = cfg
DispatchQueue.main.async { Locker.shared.lock() }
app.run()
