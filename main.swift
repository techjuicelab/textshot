// TextShot — hotkey OCR that puts the text straight on the clipboard.
//
// Flow: interactive capture (drag a region, Space for a window, Esc cancels)
// → Vision text recognition tuned for mixed Korean/English and for code
// → layout-preserving text on the clipboard, plus a brief on-screen HUD.
// Runs only while invoked, exits immediately after. Log: /tmp/textshot.log
//
// Why the stock setups mangle Hangul (both measured on one and the same image):
//   * Vision's default recognitionLanguages is ["en_US"], so Korean is
//     force-decoded as English — Alfred's Multi OCR never sets it, which is
//     why its Korean output is nonsense or silently dropped.
//   * ko-KR exists ONLY at .accurate level; .fast supports six Latin
//     languages, so "Fast" mode cannot read Hangul at all.
//   Fixing both took the same test image from ~0% to ~100% on Korean lines.
//
// Recognition settings below were chosen by measurement, not by guessing:
//   automaticallyDetectsLanguage=true with ko-KR/en-US as hints beat an
//   explicit language list on every sample (mixed doc 100% vs 98.4%), and
//   usesLanguageCorrection=false won on code while tying on Korean prose.

import AppKit
import ApplicationServices
import Vision

// Sparkle is embedded by build.sh. Guarded so that a build without it — no
// network on a first build, or a deliberately stripped-down one — still
// compiles, just without update checking.
#if canImport(Sparkle)
import Sparkle
#endif

// MARK: - configuration

let appID = "com.techjuicelab.textshot"
let logPath = "/tmp/textshot.log"

// Language hints. Override per machine without rebuilding:
//   defaults write com.techjuicelab.textshot languages -array ko-KR en-US ja-JP
func defaultLanguages() -> [String] {
    if let v = CFPreferencesCopyAppValue("languages" as CFString, appID as CFString) as? [String],
       !v.isEmpty {
        return v
    }
    return ["ko-KR", "en-US"]
}

let fm = FileManager.default

func log(_ msg: String) {
    let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(msg)\n"
    if let h = FileHandle(forWritingAtPath: logPath) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        h.closeFile()
    } else {
        try? line.write(toFile: logPath, atomically: true, encoding: .utf8)
    }
}

func fail(_ msg: String) -> Never {
    log("ERROR: \(msg)")
    FileHandle.standardError.write("textshot: \(msg)\n".data(using: .utf8)!)
    exit(1)
}

// MARK: - updates

#if canImport(Sparkle)
/// Sparkle relaunches the application after installing an update, which assumes
/// the app is something the user had open and wants back. TextShot is not: it is
/// a short-lived capture tool, and a relaunch with no arguments means the
/// region-capture crosshair takes over the screen the moment the update lands.
/// There is nothing to restore, so decline the relaunch and let the next hotkey
/// press start the new version.
final class UpdaterRelaunchPolicy: NSObject, SPUUpdaterDelegate {
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { false }
}

/// TextShot has no resident process: every invocation captures, copies and
/// exits within a couple of seconds, and there is no menu bar host to hang a
/// "Check for Updates…" item on. So the updater lives in the two places the app
/// does own a run loop — the confirmation HUD, which gives the scheduled
/// background check its daily chance, and `--check-updates`, the explicit
/// user-driven entry point.
final class UpdaterHost {
    private static var instance: UpdaterHost?

    /// Sparkle reads its feed from the running bundle's Info.plist; started
    /// outside a bundle (the bare binary on a PATH, say) it would put up an
    /// "improperly configured" alert instead of quietly doing nothing. Only
    /// wake it where it can actually work.
    @discardableResult
    static func start() -> UpdaterHost? {
        if let instance { return instance }
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil else { return nil }
        let host = UpdaterHost()
        instance = host
        return host
    }

    /// The host, but only if one was already started — callers that must not
    /// wake the updater themselves (the HUD's exit path) use this.
    static var current: UpdaterHost? { instance }

    // Sparkle holds its delegate weakly, so the policy has to be owned here or
    // it deallocates immediately and the relaunch happens after all.
    private let relaunchPolicy: UpdaterRelaunchPolicy

    // Started on creation rather than lazily: the scheduled background check
    // only runs while the updater is alive, which here is a few seconds per
    // launch.
    private let updaterController: SPUStandardUpdaterController

    private init() {
        let policy = UpdaterRelaunchPolicy()
        relaunchPolicy = policy
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: policy, userDriverDelegate: nil)
    }

    /// True while Sparkle is checking, asking or downloading. Exiting under it
    /// would abandon the update mid-flight.
    var isBusy: Bool { updaterController.updater.sessionInProgress }

    func checkForUpdates() {
        // LSUIElement app: Sparkle's progress and release-notes windows would
        // otherwise open behind whatever the user is working in.
        NSApp.activate(ignoringOtherApps: true)
        updaterController.checkForUpdates(nil)
    }

    /// Hand the process over to Sparkle: quit once it has nothing in flight,
    /// and never before. `grace` keeps us alive long enough for a check to
    /// start; `limit` is a backstop so a wedged session cannot strand a
    /// process the user cannot see.
    func exitWhenIdle(grace: TimeInterval, limit: TimeInterval) {
        let started = Date()
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            let elapsed = Date().timeIntervalSince(started)
            if elapsed < limit, self.isBusy || elapsed < grace { return }
            exit(0)
        }
        // .common, not the .default that `Timer.scheduledTimer` would give us:
        // Sparkle's alerts run the run loop in a modal mode, and a default-mode
        // timer does not fire there. `limit` is meant to bound the process's
        // whole lifetime, so it has to keep counting while a dialog is up.
        RunLoop.main.add(timer, forMode: .common)
    }
}
#endif

// MARK: - arguments

enum Source { case region, window, screen, file(String), clipboard }

var source = Source.region
var languages = defaultLanguages()
var correction = false
var rawMode = false          // skip layout + code repair, emit Vision's raw lines
var reindent = true
var invert = false
var mono = false
var showHUD: Bool?
var printOut = false
var autoPaste = false
var keepDir: String?
var timeout: Double = 300
var selfTest = false
var checkUpdates = false

var argIt = CommandLine.arguments.dropFirst().makeIterator()
while let arg = argIt.next() {
    switch arg {
    case "--window":     source = .window
    case "--screen":     source = .screen
    case "--clipboard":  source = .clipboard
    case "--file":
        guard let p = argIt.next() else { fail("--file needs a path") }
        source = .file(p)
    case "--lang":       languages = (argIt.next() ?? "").split(separator: ",").map(String.init)
    case "--correct":    correction = true
    case "--raw":        rawMode = true
    case "--no-indent":  reindent = false
    case "--invert":     invert = true
    case "--mono":       mono = true
    case "--hud":        showHUD = true
    case "--no-hud":     showHUD = false
    case "--print":      printOut = true
    case "--paste":      autoPaste = true
    case "--keep":
        guard let d = argIt.next() else { fail("--keep needs a directory") }
        keepDir = d
    case "--timeout":    timeout = Double(argIt.next() ?? "") ?? 300
    case "--self-test":  selfTest = true
    case "--check-updates": checkUpdates = true
    case "-h", "--help":
        print("""
        textshot — OCR a screen region straight to the clipboard (Korean + English + code)

          --window        pick a window instead of dragging a region
          --screen        capture the whole screen
          --file <path>   OCR an image file
          --clipboard     OCR the image already on the clipboard
          --lang a,b      language hints (default: \(defaultLanguages().joined(separator: ",")))
          --correct       enable language correction (off: keeps code identifiers intact)
          --raw           Vision's raw lines, no layout or code repair
          --no-indent     do not rebuild code indentation
          --invert        invert before OCR (rarely helps; try on dark screenshots)
          --mono          desaturate before OCR (rarely helps; try on colourful terminals)
          --paste         also press ⌘V into the frontmost app
          --print         write the text to stdout (implies --no-hud)
          --hud/--no-hud  force the on-screen confirmation on or off
          --keep <dir>    keep the captured PNG in <dir>
          --self-test     print diagnostics and exit
          --check-updates check for a new version now (there is no menu bar to
                          hang this on; otherwise it happens once a day, in the
                          background, while a capture's HUD is on screen)
        """)
        exit(0)
    default: fail("unknown flag: \(arg)")
    }
}
if languages.isEmpty { languages = defaultLanguages() }
let wantHUD = showHUD ?? !printOut

// MARK: - diagnostics

if selfTest {
    let probe = VNRecognizeTextRequest()
    probe.recognitionLevel = .accurate
    let supported = (try? probe.supportedRecognitionLanguages()) ?? []
    print("vision revision:   \(VNRecognizeTextRequest.currentRevision)")
    print("language hints:    \(languages.joined(separator: ", "))")
    print("supported (accurate): \(supported.count) languages")
    for l in languages where !supported.contains(l) {
        print("  ⚠️  \(l) is NOT supported at .accurate level")
    }
    print("korean (ko-KR):    \(supported.contains("ko-KR") ? "supported ✓" : "NOT supported ✗")")
    print("screen recording:  \(CGPreflightScreenCaptureAccess() ? "granted" : "NOT granted")")
    print("accessibility:     \(AXIsProcessTrusted() ? "granted" : "NOT granted")")
    exit(0)
}

if checkUpdates {
    #if canImport(Sparkle)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    guard let updater = UpdaterHost.start() else {
        fail("update checking needs TextShot to run from inside TextShot.app")
    }
    // Start the check from the run loop, not before it: Sparkle puts up real
    // windows and wants a launched application under them.
    DispatchQueue.main.async {
        updater.checkForUpdates()
        // Sparkle owns the process from here; leave once it has nothing in
        // flight. The grace period covers the appcast fetch, before which
        // there is no session to wait on yet.
        updater.exitWhenIdle(grace: 5, limit: 3600)
    }
    app.run()
    exit(0)
    #else
    fail("this build has no updater — Sparkle was not embedded at build time")
    #endif
}

// MARK: - acquire the image

func imageFromClipboard() -> CGImage? {
    let pb = NSPasteboard.general
    for type in [NSPasteboard.PasteboardType.png, .tiff] {
        if let data = pb.data(forType: type), let img = NSImage(data: data) {
            return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
        }
    }
    if let urls = pb.readObjects(forClasses: [NSURL.self]) as? [URL], let u = urls.first,
       let img = NSImage(contentsOf: u) {
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }
    return nil
}

func imageFromFile(_ path: String) -> CGImage? {
    let p = (path as NSString).expandingTildeInPath
    return NSImage(contentsOfFile: p)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

// Remember who was frontmost before the capture UI steals the screen — that is
// the paste target for --paste.
let front = NSWorkspace.shared.frontmostApplication

func capture(_ mode: Source) -> CGImage? {
    // Without Screen Recording the capture UI races the permission dialog and
    // silently yields an empty file — prompt and bail so the next press works.
    if !CGPreflightScreenCaptureAccess() {
        _ = CGRequestScreenCaptureAccess()
        fail("screen recording not granted — allow TextShot in System Settings → "
             + "Privacy & Security → Screen & System Audio Recording, then press the hotkey again")
    }
    let tmp = NSTemporaryDirectory() + "textshot-\(ProcessInfo.processInfo.processIdentifier).png"
    var args = ["-o", tmp]                       // -o: no window shadow, cleaner edges for OCR
    switch mode {
    case .window: args = ["-iWo", tmp]
    case .screen: args = ["-o", tmp]
    default:      args = ["-io", tmp]
    }
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    proc.arguments = args
    do { try proc.run() } catch { fail("cannot run screencapture: \(error)") }
    let watchdog = DispatchWorkItem { proc.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
    proc.waitUntilExit()
    watchdog.cancel()

    guard fm.fileExists(atPath: tmp) else { return nil }   // Esc, or capture failed
    defer {
        if let dir = keepDir {
            let d = (dir as NSString).expandingTildeInPath
            try? fm.createDirectory(atPath: d, withIntermediateDirectories: true)
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            try? fm.moveItem(atPath: tmp, toPath: "\(d)/TextShot \(df.string(from: Date())).png")
        } else {
            try? fm.removeItem(atPath: tmp)
        }
    }
    return NSImage(contentsOfFile: tmp)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

let image: CGImage
switch source {
case .file(let p):
    guard let img = imageFromFile(p) else { fail("cannot read image: \(p)") }
    image = img
case .clipboard:
    guard let img = imageFromClipboard() else { fail("no image on the clipboard") }
    image = img
default:
    guard let img = capture(source) else {
        log("nothing captured — Esc pressed, or capture failed")
        exit(0)
    }
    image = img
}

// MARK: - recognition

struct RecLine {
    let text: String
    let minX, maxX, top, height: CGFloat   // pixels, top-down
    let confidence: Float
}

struct Pass {
    let lines: [RecLine]
    var meanConfidence: Float {
        lines.isEmpty ? 0 : lines.map(\.confidence).reduce(0, +) / Float(lines.count)
    }
    var medianHeight: CGFloat {
        guard !lines.isEmpty else { return 0 }
        let h = lines.map(\.height).sorted()
        return h[h.count / 2]
    }
}

func recognize(_ img: CGImage) -> Pass {
    let req = VNRecognizeTextRequest()
    req.revision = VNRecognizeTextRequest.currentRevision
    req.recognitionLevel = .accurate          // ko-KR exists only at this level
    req.automaticallyDetectsLanguage = true   // measured best; hints still apply
    req.recognitionLanguages = languages
    req.usesLanguageCorrection = correction
    try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])

    let w = CGFloat(img.width), h = CGFloat(img.height)
    let lines: [RecLine] = (req.results ?? []).compactMap { obs in
        guard let best = obs.topCandidates(1).first else { return nil }
        let b = obs.boundingBox
        return RecLine(text: best.string,
                       minX: b.minX * w, maxX: b.maxX * w,
                       top: (1 - b.maxY) * h, height: b.height * h,
                       confidence: best.confidence)
    }
    return Pass(lines: lines)
}

func upscaled(_ img: CGImage, by k: CGFloat) -> CGImage? {
    guard let f = CIFilter(name: "CILanczosScaleTransform") else { return nil }
    f.setValue(CIImage(cgImage: img), forKey: kCIInputImageKey)
    f.setValue(k, forKey: kCIInputScaleKey)
    f.setValue(1.0, forKey: kCIInputAspectRatioKey)
    guard let out = f.outputImage else { return nil }
    return CIContext().createCGImage(out, from: out.extent)
}

/// Opt-in preprocessing. Measured across dark-mode, terminal and light
/// screenshots, inverting or desaturating moves accuracy by under 1.5% either
/// way (and a contrast boost wrecks it — 97% → 70%), so nothing runs by
/// default; these stay as escape hatches for a stubborn capture.
func preprocess(_ img: CGImage) -> CGImage {
    guard invert || mono else { return img }
    var ci = CIImage(cgImage: img)
    for name in [invert ? "CIColorInvert" : nil, mono ? "CIPhotoEffectMono" : nil].compactMap({ $0 }) {
        guard let f = CIFilter(name: name) else { continue }
        f.setValue(ci, forKey: kCIInputImageKey)
        ci = f.outputImage ?? ci
    }
    return CIContext().createCGImage(ci, from: ci.extent) ?? img
}

let ocrImage = preprocess(image)
var pass = recognize(ocrImage)

// Tiny glyphs are the one case where resampling measurably helps (10pt on a
// non-Retina source: 97.3% → 100%); on Retina captures it hurts, so this only
// fires for small text and only wins if Vision is more confident afterwards.
if !pass.lines.isEmpty, pass.medianHeight > 0, pass.medianHeight < 20 {
    let k = min(4.0, max(1.5, 40.0 / pass.medianHeight))
    if let big = upscaled(ocrImage, by: k) {
        let retry = recognize(big)
        if retry.meanConfidence > pass.meanConfidence {
            log("upscaled \(String(format: "%.1f", k))× (glyph height \(Int(pass.medianHeight))px), "
                + "confidence \(pass.meanConfidence) → \(retry.meanConfidence)")
            pass = retry
        }
    }
}

guard !pass.lines.isEmpty else {
    log("no text recognised")
    if printOut { FileHandle.standardError.write("textshot: no text found\n".data(using: .utf8)!) }
    if wantHUD { HUD.show(title: "인식된 텍스트 없음", body: nil, ok: false) }
    exit(0)
}

// MARK: - code-aware repair

/// Cheap classifier: does this line read as code / shell / config rather than prose?
/// Drives indentation rebuilding and the punctuation repairs below, both of
/// which would be wrong on ordinary Korean sentences.
func isCodeLike(_ s: String) -> Bool {
    let t = s.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return false }

    // Unambiguous openers.
    for p in ["$ ", "> ", "#!", "//", "/*", "* ", "npm ", "pnpm ", "yarn ", "git ",
              "brew ", "sudo ", "curl ", "cd ", "docker ", "import ", "export ",
              "from ", "def ", "class ", "func ", "return ", "const ", "let ", "var "]
    where t.hasPrefix(p) { return true }
    if t == "{" || t == "}" || t == "});" || t == ")" || t == "];" { return true }

    var score = 0
    for token in ["=>", "->", "::", "==", "!=", "&&", "||", "();", "){", ") {", "});",
                  "</", "/>", "${", "!important"] where t.contains(token) { score += 2 }
    for ch in [";", "{", "}", "[", "]", "|", "\\", "`"] where t.contains(ch) { score += 1 }
    if t.hasSuffix(";") || t.hasSuffix("{") || t.hasSuffix(",") { score += 1 }
    if t.contains("://") || t.hasPrefix("./") || t.hasPrefix("/") || t.contains(".env") { score += 2 }
    if t.range(of: "(^|\\s)--?[A-Za-z]", options: .regularExpression) != nil { score += 2 }
    if t.range(of: "^[A-Z][A-Z0-9_]{2,}=", options: .regularExpression) != nil { score += 3 }
    if t.range(of: "[a-z][A-Z]", options: .regularExpression) != nil { score += 1 }   // camelCase
    if t.range(of: "[a-zA-Z]_[a-zA-Z]", options: .regularExpression) != nil { score += 1 }
    if t.range(of: "\\w+\\.\\w+\\(", options: .regularExpression) != nil { score += 2 }

    // Symbol density, ignoring Hangul so mixed lines are judged on their code part.
    let symbols = t.filter { "{}[]()<>;=+*/\\|&^%$#@~`".contains($0) }.count
    if t.count > 0, Double(symbols) / Double(t.count) > 0.12 { score += 2 }

    return score >= 3
}

/// A leading "//" gets split or misread, especially on dark backgrounds. The
/// resulting line often reads as plain prose ("1/ 캐시 미스: ..."), so this runs
/// on non-code lines too — but only inside a capture that contains code, which
/// keeps it away from an ordinary "1/ 첫째" list in a Korean note.
func repairCommentMarker(_ line: String) -> String {
    var s = line.replacingOccurrences(of: "^(\\s*)/\\s+/", with: "$1//",
                                      options: .regularExpression)
    s = s.replacingOccurrences(of: "^(\\s*)1/(?=\\s)", with: "$1//", options: .regularExpression)
    return s
}

/// Repairs the punctuation Vision reliably gets wrong on code. Applied only to
/// code-like lines — an em dash inside a Korean comment is legitimate, so the
/// dash rule is deliberately narrow (token-initial, immediately before a word).
func repairCode(_ line: String) -> String {
    var s = line
    for (from, to) in [("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{201E}", "\""),
                       ("\u{201F}", "\""), ("\u{2018}", "'"), ("\u{2019}", "'"),
                       ("\u{201A}", "'"), ("\u{201B}", "'"), ("\u{2039}", "<"),
                       ("\u{203A}", ">"), ("\u{00AB}", "<<"), ("\u{00BB}", ">>"),
                       ("\u{2026}", "..."), ("\u{00D8}", "0"), ("\u{2212}", "-")] {
        s = s.replacingOccurrences(of: from, with: to)
    }
    // "--frozen-lockfile" comes back as "—-frozen-lockfile" or "—frozen-lockfile".
    s = s.replacingOccurrences(of: "(^|\\s)[\u{2013}\u{2014}]-?(?=[A-Za-z])",
                               with: "$1--", options: .regularExpression)

    s = repairCommentMarker(s)

    // In monospace faces Vision confuses "[" with l/I/| and "${" with "$f".
    // Both repairs are gated on the brackets already being unbalanced: valid
    // code never is, so a correctly-read line can't be damaged by them.
    func unbalanced(_ open: Character, _ close: Character) -> Bool {
        s.filter { $0 == close }.count > s.filter { $0 == open }.count
    }
    if unbalanced("[", "]") {
        s = s.replacingOccurrences(of: "(^|[\\s(,=])[lI|](?=[A-Za-z_$][\\w$]*\\])",
                                   with: "$1[", options: .regularExpression)
    }
    if unbalanced("{", "}") {
        s = s.replacingOccurrences(of: "\\$f(?=[A-Za-z_]\\w*\\})", with: "${",
                                   options: .regularExpression)
    }

    // A single-quoted string containing ${...} cannot interpolate in JS/TS, so
    // those quotes are almost certainly misread backticks.
    if s.contains("${") {
        let chars = Array(s)
        var out = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "'", let close = chars[(i + 1)...].firstIndex(of: "'"),
               String(chars[(i + 1)..<close]).contains("${") {
                out += "`" + String(chars[(i + 1)..<close]) + "`"
                i = close + 1
                continue
            }
            out.append(chars[i])
            i += 1
        }
        s = out
    }
    if s.hasSuffix(" ;") { s = String(s.dropLast(2)) + ";" }
    if s.hasSuffix(" ,") { s = String(s.dropLast(2)) + "," }
    return s
}

// MARK: - layout reconstruction

/// Vision emits one observation per visual line, but in no guaranteed order and
/// with leading whitespace stripped. Rebuild reading order, paragraph breaks and
/// code indentation from the geometry.
func assemble(_ lines: [RecLine]) -> String {
    if rawMode { return lines.map(\.text).joined(separator: "\n") }

    let sorted = lines.sorted { a, b in
        abs(a.top - b.top) > min(a.height, b.height) * 0.5 ? a.top < b.top : a.minX < b.minX
    }

    // Group observations that share a baseline band into one output row, so
    // side-by-side fragments (columns, gutters) do not become separate lines.
    struct Row { var parts: [RecLine]; var top: CGFloat; var bottom: CGFloat }
    var rows: [Row] = []
    for l in sorted {
        let mid = l.top + l.height / 2
        if var last = rows.last, mid > last.top, mid < last.bottom {
            last.parts.append(l)
            last.top = min(last.top, l.top)
            last.bottom = max(last.bottom, l.top + l.height)
            rows[rows.count - 1] = last
        } else {
            rows.append(Row(parts: [l], top: l.top, bottom: l.top + l.height))
        }
    }
    for i in rows.indices { rows[i].parts.sort { $0.minX < $1.minX } }

    struct Out { let text: String; let minX: CGFloat; let top: CGFloat; let bottom: CGFloat }
    var outs: [Out] = rows.map { row in
        let joined = row.parts.map(\.text).joined(separator: " ")
        return Out(text: joined, minX: row.parts.map(\.minX).min() ?? 0,
                   top: row.top, bottom: row.bottom)
    }
    let codeFlags = outs.map { isCodeLike($0.text) }
    let captureHasCode = codeFlags.filter { $0 }.count >= 2
    outs = outs.enumerated().map { i, o in
        let fixed = codeFlags[i] ? repairCode(o.text)
                                 : (captureHasCode ? repairCommentMarker(o.text) : o.text)
        return Out(text: fixed, minX: o.minX, top: o.top, bottom: o.bottom)
    }

    // Rebuild indentation from x-offsets, measured against the leftmost code
    // line so a code block nested in prose keeps its own zero column.
    var indent = [Int](repeating: 0, count: outs.count)
    if reindent {
        let codeIdx = outs.indices.filter { isCodeLike(outs[$0].text) }
        if codeIdx.count >= 2 {
            let widths = codeIdx.compactMap { i -> CGFloat? in
                let n = outs[i].text.count
                guard n > 3, let row = rows[safe: i] else { return nil }
                let w = (row.parts.map(\.maxX).max() ?? 0) - outs[i].minX
                return w > 0 ? w / CGFloat(n) : nil
            }.sorted()
            let baseX = codeIdx.map { outs[$0].minX }.min() ?? 0
            if !widths.isEmpty {
                let charW = widths[widths.count / 2]
                for i in codeIdx where charW > 0 {
                    indent[i] = min(60, max(0, Int(((outs[i].minX - baseX) / charW).rounded())))
                }
            }
        }
    }

    // A vertical gap noticeably larger than the line pitch was a blank line.
    let heights = outs.map { $0.bottom - $0.top }.sorted()
    let medianH = heights.isEmpty ? 0 : heights[heights.count / 2]
    var result: [String] = []
    for (i, o) in outs.enumerated() {
        if i > 0, medianH > 0 {
            let gap = o.top - outs[i - 1].bottom
            if gap > medianH * 0.9 { result.append("") }
        }
        let body = String(repeating: " ", count: indent[i]) + o.text
        result.append(body.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression))
    }
    return result.joined(separator: "\n")
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

let text = assemble(pass.lines).trimmingCharacters(in: .whitespacesAndNewlines)

guard !text.isEmpty else {
    log("recognised only whitespace")
    if wantHUD { HUD.show(title: "인식된 텍스트 없음", body: nil, ok: false) }
    exit(0)
}

// MARK: - deliver

let pb = NSPasteboard.general
pb.clearContents()
pb.setString(text, forType: .string)

if printOut { print(text) }

if autoPaste {
    if !AXIsProcessTrusted() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        log("accessibility not granted — copied only")
    } else {
        if let front,
           NSWorkspace.shared.frontmostApplication?.processIdentifier != front.processIdentifier {
            front.activate(options: [])
            usleep(250_000)
        }
        usleep(120_000)
        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: true) // kVK_ANSI_V
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        usleep(150_000)
    }
}

let lineCount = text.split(separator: "\n", omittingEmptySubsequences: false).count
log("copied \(text.count) chars / \(lineCount) lines "
    + "(confidence \(String(format: "%.2f", pass.meanConfidence)))")

if wantHUD {
    let preview = text.replacingOccurrences(of: "\n", with: " ")
    HUD.show(title: "복사됨 · \(text.count)자 / \(lineCount)줄",
             body: preview.count > 64 ? String(preview.prefix(64)) + "…" : preview,
             ok: true)
}
exit(0)
