import AppKit
import QuartzCore

// A window that says, in a pattern a program can read back, when each of its
// frames was drawn — and that changes when it is clicked or typed at.
//
//   Stimulus --origin 0,0 --cell 16 --load calm|scroll|motion --log /path/file
//
// The code block is 11 cells by 8, framed in magenta so that a reader can
// find it in a picture of the screen, at any scale:
//
//   bits  0–7    0xA5, so a reader knows it has the right place
//   bits  8–55   when this frame is due on the display, in microseconds of
//                the machine's uptime
//   bits 56–71   a counter that goes up by one each frame
//   bits 72–79   how many clicks and key presses have arrived so far
//   bits 80–87   CRC-8 of the ten bytes before it

struct Options {
    var origin = CGPoint(x: 0, y: 0)       // top-left, in points, from the top-left of the screen
    var cell: CGFloat = 16                  // points
    var load = "calm"
    var logPath: String?
    var size = CGSize(width: 960, height: 600)
    var screenIndex = 0
}

func parseOptions() -> Options {
    var options = Options()
    var arguments = Array(CommandLine.arguments.dropFirst())
    func pair(_ text: String) -> (CGFloat, CGFloat)? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == "x" }).compactMap { Double($0) }
        return parts.count == 2 ? (CGFloat(parts[0]), CGFloat(parts[1])) : nil
    }
    while !arguments.isEmpty {
        let argument = arguments.removeFirst()
        func value() -> String { arguments.isEmpty ? "" : arguments.removeFirst() }
        switch argument {
        case "--origin": if let (x, y) = pair(value()) { options.origin = CGPoint(x: x, y: y) }
        case "--size": if let (w, h) = pair(value()) { options.size = CGSize(width: w, height: h) }
        case "--cell": options.cell = CGFloat(Double(value()) ?? 16)
        case "--load": options.load = value()
        case "--log": options.logPath = value()
        case "--screen": options.screenIndex = Int(value()) ?? 0
        default: break
        }
    }
    return options
}

enum Code {
    static let columns = 11
    static let rows = 8

    static func crc8(_ bytes: [UInt8]) -> UInt8 {
        var crc: UInt8 = 0
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? (crc << 1) ^ 0x07 : crc << 1
            }
        }
        return crc
    }

    /// The eleven bytes shown for a frame.
    static func bytes(microseconds: UInt64, counter: UInt16, events: UInt8) -> [UInt8] {
        var bytes: [UInt8] = [0xA5]
        for shift in stride(from: 40, through: 0, by: -8) {
            bytes.append(UInt8((microseconds >> UInt64(shift)) & 0xFF))
        }
        bytes.append(UInt8(counter >> 8))
        bytes.append(UInt8(counter & 0xFF))
        bytes.append(events)
        bytes.append(crc8(bytes))
        return bytes
    }
}

final class StimulusView: NSView {
    let options: Options
    private var cells: [CALayer] = []
    private var link: CADisplayLink?
    private var counter: UInt16 = 0
    private var events: UInt8 = 0
    private let patch = CALayer()
    private let scroller = CALayer()
    private var movers: [CALayer] = []
    private var log: FileHandle?
    private var started = CACurrentMediaTime()
    private let label = CATextLayer()

    init(options: Options) {
        self.options = options
        super.init(frame: CGRect(origin: .zero, size: options.size))
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.12, alpha: 1).cgColor
        if let path = options.logPath {
            FileManager.default.createFile(atPath: path, contents: nil)
            log = FileHandle(forWritingAtPath: path)
        }
        buildCode()
        buildLoad()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var codeFrame: CGRect {
        // One cell of magenta all round the block.
        let cell = options.cell
        return CGRect(x: 0, y: 0, width: cell * CGFloat(Code.columns + 2), height: cell * CGFloat(Code.rows + 2))
    }

    private func buildCode() {
        guard let layer else { return }
        let cell = options.cell
        let frame = CALayer()
        frame.frame = codeFrame
        frame.backgroundColor = CGColor(red: 1, green: 0, blue: 1, alpha: 1)
        layer.addSublayer(frame)
        for row in 0..<Code.rows {
            for column in 0..<Code.columns {
                let one = CALayer()
                one.frame = CGRect(
                    x: cell * CGFloat(column + 1), y: cell * CGFloat(row + 1), width: cell, height: cell)
                one.backgroundColor = .black
                frame.addSublayer(one)
                cells.append(one)
            }
        }
        // What a click or a key press changes: a patch a person can see too.
        patch.frame = CGRect(x: codeFrame.maxX + cell, y: 0, width: cell * 6, height: codeFrame.height)
        patch.backgroundColor = CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
        layer.addSublayer(patch)

        label.frame = CGRect(x: patch.frame.maxX + cell, y: 0, width: 420, height: codeFrame.height)
        label.fontSize = 13
        label.foregroundColor = NSColor(white: 0.8, alpha: 1).cgColor
        label.contentsScale = 2
        label.isWrapped = true
        layer.addSublayer(label)
    }

    private func buildLoad() {
        guard let layer else { return }
        let area = CGRect(
            x: 0, y: codeFrame.maxY + options.cell,
            width: bounds.width, height: bounds.height - codeFrame.maxY - options.cell)
        let clip = CALayer()
        clip.frame = area
        clip.masksToBounds = true
        clip.backgroundColor = NSColor(white: 0.98, alpha: 1).cgColor
        layer.addSublayer(clip)

        switch options.load {
        case "scroll":
            // A page of text going by, as when reading or looking through code.
            var lines: [String] = []
            let words = ["let", "frame", "= decoder", ".next()", "// keep the newest", "guard", "else { return }",
                         "session", ".present(frame)", "for band in bands", "{", "}", "func compose(_ bands: [Band])",
                         "return surface", "await", "render", "queue.async", "pixelBuffer", "timestamp"]
            var seed: UInt64 = 0x9E3779B97F4A7C15
            func next() -> Int {
                seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
                return Int(seed % 1_000_000)
            }
            for number in 0..<400 {
                var line = String(format: "%4d  ", number)
                for _ in 0..<(3 + next() % 9) { line += words[next() % words.count] + " " }
                lines.append(line)
            }
            let text = CATextLayer()
            text.string = lines.joined(separator: "\n")
            text.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            text.fontSize = 13
            text.foregroundColor = NSColor(white: 0.1, alpha: 1).cgColor
            text.contentsScale = window?.backingScaleFactor ?? 2
            text.frame = CGRect(x: 12, y: 0, width: area.width - 24, height: 400 * 16.5)
            scroller.frame = CGRect(x: 0, y: 0, width: area.width, height: 400 * 16.5)
            scroller.addSublayer(text)
            clip.addSublayer(scroller)
        case "motion":
            // Most of the picture changing every frame, as a video or a game does.
            let gradient = CAGradientLayer()
            gradient.frame = CGRect(x: -area.width, y: 0, width: area.width * 3, height: area.height)
            gradient.colors = [
                CGColor(red: 0.95, green: 0.3, blue: 0.2, alpha: 1), CGColor(red: 0.2, green: 0.6, blue: 0.95, alpha: 1),
                CGColor(red: 0.3, green: 0.9, blue: 0.4, alpha: 1), CGColor(red: 0.95, green: 0.85, blue: 0.2, alpha: 1),
                CGColor(red: 0.95, green: 0.3, blue: 0.2, alpha: 1),
            ]
            gradient.startPoint = CGPoint(x: 0, y: 0)
            gradient.endPoint = CGPoint(x: 1, y: 1)
            clip.addSublayer(gradient)
            movers.append(gradient)
            for index in 0..<24 {
                let shape = CALayer()
                let side = CGFloat(40 + (index * 37) % 160)
                shape.bounds = CGRect(x: 0, y: 0, width: side, height: side)
                shape.cornerRadius = index % 2 == 0 ? side / 2 : 8
                shape.backgroundColor = CGColor(
                    red: CGFloat((index * 53) % 255) / 255, green: CGFloat((index * 97) % 255) / 255,
                    blue: CGFloat((index * 29) % 255) / 255, alpha: 0.85)
                clip.addSublayer(shape)
                movers.append(shape)
            }
        default:
            break
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, link == nil else { return }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        window?.makeFirstResponder(self)
    }

    @objc private func step(_ link: CADisplayLink) {
        counter &+= 1
        let due = link.targetTimestamp
        let microseconds = UInt64(max(0, due) * 1_000_000)
        let bytes = Code.bytes(microseconds: microseconds, counter: counter, events: events)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, cell) in cells.enumerated() {
            let bit = (bytes[index / 8] >> UInt8(7 - index % 8)) & 1
            cell.backgroundColor = bit == 1 ? .white : .black
        }
        let elapsed = due - started
        switch options.load {
        case "scroll":
            let travel = scroller.frame.height - (bounds.height - codeFrame.maxY)
            // 600 points a second down the page and back.
            let phase = (elapsed * 600).truncatingRemainder(dividingBy: Double(travel) * 2)
            let offset = phase < Double(travel) ? phase : Double(travel) * 2 - phase
            scroller.frame.origin.y = -CGFloat(offset)
        case "motion":
            if let gradient = movers.first {
                gradient.frame.origin.x = -bounds.width + CGFloat((elapsed * 400).truncatingRemainder(dividingBy: Double(bounds.width)))
            }
            for (index, shape) in movers.dropFirst().enumerated() {
                let speed = 0.4 + Double(index % 7) * 0.13
                let x = (sin(elapsed * speed + Double(index)) * 0.5 + 0.5) * Double(bounds.width)
                let y = (cos(elapsed * speed * 1.3 + Double(index) * 2) * 0.5 + 0.5) * Double(bounds.height - codeFrame.maxY)
                shape.position = CGPoint(x: x, y: y)
            }
        default:
            break
        }
        CATransaction.commit()

        if counter % 30 == 0 {
            label.string = "frame \(counter)  events \(events)  load \(options.load)"
        }
        write("f \(counter) \(microseconds) \(UInt64(link.timestamp * 1_000_000)) \(events)\n")
    }

    private func write(_ line: String) {
        log?.write(Data(line.utf8))
    }

    private func noteEvent(_ kind: String) {
        events &+= 1
        let now = UInt64(CACurrentMediaTime() * 1_000_000)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        patch.backgroundColor = events % 2 == 0
            ? CGColor(red: 0.1, green: 0.4, blue: 0.9, alpha: 1)
            : CGColor(red: 0.95, green: 0.75, blue: 0.1, alpha: 1)
        CATransaction.commit()
        write("e \(events) \(now) \(kind)\n")
    }

    override func mouseDown(with event: NSEvent) { noteEvent("mouseDown") }
    override func keyDown(with event: NSEvent) { noteEvent("keyDown") }
}

final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let options = parseOptions()
        let screens = NSScreen.screens
        let screen = screens.indices.contains(options.screenIndex) ? screens[options.screenIndex] : (NSScreen.main ?? screens[0])
        let frame = CGRect(
            x: screen.frame.minX + options.origin.x,
            y: screen.frame.maxY - options.origin.y - options.size.height,
            width: options.size.width, height: options.size.height)
        let window = KeyWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = true
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.contentView = StimulusView(options: options)
        window.setFrame(frame, display: true)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
        let scale = window.backingScaleFactor
        print("stimulus: screen \(Int(screen.frame.width))x\(Int(screen.frame.height)) scale \(scale) "
            + "window \(Int(frame.width))x\(Int(frame.height)) at \(Int(options.origin.x)),\(Int(options.origin.y)) "
            + "cell \(options.cell) load \(options.load) refresh \(screen.maximumFramesPerSecond)")
        fflush(stdout)
    }
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
