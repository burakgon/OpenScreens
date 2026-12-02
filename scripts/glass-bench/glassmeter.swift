import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

// Watches the screen and writes down, for every picture the display showed,
// what each copy of the stimulus code in it said.
//
//   GlassMeter --seconds 20 --out /path/file.jsonl
//
// The stimulus shows when each of its frames was due. A viewer window open to
// this same Mac shows the stimulus again, later. Reading both out of one
// picture of the screen gives how much later, with nothing assumed about the
// viewer: it is measured the same way for any app.

struct CodeBox {
    var x: Int, y: Int, width: Int, height: Int
}

struct Reading {
    var box: CodeBox
    var valid = false
    var microseconds: UInt64 = 0
    var counter: Int = 0
    var events: Int = 0
}

enum Code {
    static let columns = 11
    static let rows = 8

    static func crc8(_ bytes: ArraySlice<UInt8>) -> UInt8 {
        var crc: UInt8 = 0
        for byte in bytes {
            crc ^= byte
            for _ in 0..<8 { crc = (crc & 0x80) != 0 ? (crc << 1) ^ 0x07 : crc << 1 }
        }
        return crc
    }
}

struct Picture {
    let base: UnsafePointer<UInt8>
    let width: Int, height: Int, bytesPerRow: Int

    @inline(__always) func isMagenta(_ x: Int, _ y: Int) -> Bool {
        let p = base + y * bytesPerRow + x * 4   // BGRA
        return p[2] > 170 && p[0] > 170 && p[1] < 110
    }

    @inline(__always) func luma(_ x: Int, _ y: Int) -> Int {
        let p = base + y * bytesPerRow + x * 4
        return (Int(p[2]) * 2 + Int(p[1]) * 5 + Int(p[0])) / 8
    }

    /// Every magenta frame in the picture, largest first.
    func findBoxes() -> [CodeBox] {
        let step = 2
        let gridWidth = width / step, gridHeight = height / step
        var mask = [Bool](repeating: false, count: gridWidth * gridHeight)
        for gy in 0..<gridHeight {
            for gx in 0..<gridWidth where isMagenta(gx * step, gy * step) {
                mask[gy * gridWidth + gx] = true
            }
        }
        var boxes: [CodeBox] = []
        var stack: [Int] = []
        for start in 0..<mask.count where mask[start] {
            var minX = Int.max, minY = Int.max, maxX = 0, maxY = 0, count = 0
            stack.append(start)
            mask[start] = false
            while let index = stack.popLast() {
                let gx = index % gridWidth, gy = index / gridWidth
                minX = min(minX, gx); maxX = max(maxX, gx); minY = min(minY, gy); maxY = max(maxY, gy)
                count += 1
                for (dx, dy) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let nx = gx + dx, ny = gy + dy
                    guard nx >= 0, ny >= 0, nx < gridWidth, ny < gridHeight else { continue }
                    let next = ny * gridWidth + nx
                    if mask[next] { mask[next] = false; stack.append(next) }
                }
            }
            let w = (maxX - minX + 1) * step, h = (maxY - minY + 1) * step
            // A frame, not a blob: 13 cells by 10, magenta only round the edge.
            guard w >= 40, h >= 30 else { continue }
            let aspect = Double(w) / Double(h)
            guard aspect > 1.2, aspect < 1.4 else { continue }
            let filled = Double(count * step * step) / Double(w * h)
            guard filled > 0.2, filled < 0.6 else { continue }
            boxes.append(refine(CodeBox(x: minX * step, y: minY * step, width: w, height: h)))
        }
        return boxes.sorted { $0.width * $0.height > $1.width * $1.height }
    }

    /// Moves each edge of a box found on the coarse grid to the exact pixel.
    private func refine(_ box: CodeBox) -> CodeBox {
        var left = box.x, right = box.x + box.width - 1, top = box.y, bottom = box.y + box.height - 1
        let midY = min(height - 1, box.y + box.height / 2), midX = min(width - 1, box.x + box.width / 2)
        while left > 0, isMagenta(left - 1, midY) { left -= 1 }
        while left < right, !isMagenta(left, midY) { left += 1 }
        while right < width - 1, isMagenta(right + 1, midY) { right += 1 }
        while right > left, !isMagenta(right, midY) { right -= 1 }
        while top > 0, isMagenta(midX, top - 1) { top -= 1 }
        while top < bottom, !isMagenta(midX, top) { top += 1 }
        while bottom < height - 1, isMagenta(midX, bottom + 1) { bottom += 1 }
        while bottom > top, !isMagenta(midX, bottom) { bottom -= 1 }
        return CodeBox(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    func read(_ box: CodeBox) -> Reading {
        var reading = Reading(box: box)
        let cellWidth = Double(box.width) / Double(Code.columns + 2)
        let cellHeight = Double(box.height) / Double(Code.rows + 2)
        var values = [Int](repeating: 0, count: Code.columns * Code.rows)
        var low = Int.max, high = Int.min
        let reach = max(0, Int(min(cellWidth, cellHeight) * 0.2))
        for row in 0..<Code.rows {
            for column in 0..<Code.columns {
                let cx = box.x + Int((Double(column) + 1.5) * cellWidth)
                let cy = box.y + Int((Double(row) + 1.5) * cellHeight)
                var sum = 0, samples = 0
                for dy in stride(from: -reach, through: reach, by: max(1, reach)) {
                    for dx in stride(from: -reach, through: reach, by: max(1, reach)) {
                        let x = min(width - 1, max(0, cx + dx)), y = min(height - 1, max(0, cy + dy))
                        sum += luma(x, y); samples += 1
                    }
                }
                let value = sum / max(1, samples)
                values[row * Code.columns + column] = value
                low = min(low, value); high = max(high, value)
            }
        }
        guard high - low > 60 else { return reading }
        let threshold = (low + high) / 2
        var bytes = [UInt8](repeating: 0, count: 11)
        for (index, value) in values.enumerated() where value > threshold {
            bytes[index / 8] |= UInt8(1 << (7 - index % 8))
        }
        guard bytes[0] == 0xA5, Code.crc8(bytes[0..<10]) == bytes[10] else { return reading }
        var microseconds: UInt64 = 0
        for index in 1...6 { microseconds = microseconds << 8 | UInt64(bytes[index]) }
        reading.valid = true
        reading.microseconds = microseconds
        reading.counter = Int(bytes[7]) << 8 | Int(bytes[8])
        reading.events = Int(bytes[9])
        return reading
    }
}

final class Meter: NSObject, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "glassmeter.frames")
    private var boxes: [CodeBox] = []
    private var framesSinceSearch = 1_000_000
    private var output: FileHandle?
    private var timebase = mach_timebase_info_data_t()
    private(set) var frames = 0
    private(set) var incomplete = 0

    init(outputPath: String) {
        super.init()
        mach_timebase_info(&timebase)
        FileManager.default.createFile(atPath: outputPath, contents: nil)
        output = FileHandle(forWritingAtPath: outputPath)
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) ?? content.displays.first else {
            throw NSError(domain: "glassmeter", code: 1, userInfo: [NSLocalizedDescriptionKey: "no display"])
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int(CGFloat(display.width) * scale)
        configuration.height = Int(CGFloat(display.height) * scale)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 240)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = false
        configuration.queueDepth = 8
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        write("{\"start\":true,\"width\":\(configuration.width),\"height\":\(configuration.height),\"display\":\(display.displayID)}\n")
    }

    func stop() async {
        try? await stream?.stopCapture()
        queue.sync { }
        try? output?.synchronize()
    }

    private func write(_ line: String) {
        output?.write(Data(line.utf8))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        write("{\"error\":\"\(error.localizedDescription)\"}\n")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let statusValue = info[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusValue) else { return }
        guard status == .complete, let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            incomplete += 1
            return
        }
        frames += 1
        let displayTicks = (info[.displayTime] as? UInt64) ?? mach_absolute_time()
        let displayMicroseconds = displayTicks * UInt64(timebase.numer) / UInt64(timebase.denom) / 1000

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return }
        let picture = Picture(
            base: UnsafePointer(base.assumingMemoryBound(to: UInt8.self)),
            width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))

        framesSinceSearch += 1
        var readings = boxes.map { picture.read($0) }
        // Look again when a copy has gone missing or was never found, but not
        // on every frame: the search costs more than the reading.
        if (readings.count < 2 || readings.contains { !$0.valid }) && framesSinceSearch >= 15 {
            framesSinceSearch = 0
            boxes = Array(picture.findBoxes().prefix(4))
            readings = boxes.map { picture.read($0) }
        }
        var line = "{\"t\":\(displayMicroseconds),\"codes\":["
        line += readings.map { r in
            "{\"x\":\(r.box.x),\"y\":\(r.box.y),\"w\":\(r.box.width),\"h\":\(r.box.height),"
                + "\"ok\":\(r.valid),\"us\":\(r.microseconds),\"n\":\(r.counter),\"e\":\(r.events)}"
        }.joined(separator: ",")
        line += "]}\n"
        write(line)
    }
}

var seconds = 10.0
var outputPath = NSTemporaryDirectory() + "glassmeter.jsonl"
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--seconds": seconds = Double(arguments.isEmpty ? "" : arguments.removeFirst()) ?? seconds
    case "--out": outputPath = arguments.isEmpty ? outputPath : arguments.removeFirst()
    default: break
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let meter = Meter(outputPath: outputPath)
Task {
    do {
        try await meter.start()
        try await Task.sleep(for: .seconds(seconds))
        await meter.stop()
        print("glassmeter: \(meter.frames) frames, \(meter.incomplete) skipped, to \(outputPath)")
        exit(0)
    } catch {
        print("glassmeter: \(error.localizedDescription)")
        exit(2)
    }
}
application.run()
