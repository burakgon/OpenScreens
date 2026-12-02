// A chart of colours on this Mac's screen, for seeing whether a copy of the
// screen shows the colours the screen shows.
//
//   ColorChart [--seconds N] [--origin X,Y] [--cell N] [--columns N]
//
// The same twelve colours twice: the upper block says its numbers are
// sRGB's, the lower block that they are Display P3's. On a display that can
// show more than sRGB the lower block is the more vivid one; on any display
// the two are told apart by what the display is asked to show.
// Prints where each patch is, in pixels from the screen's top left.
import AppKit

let colours: [(UInt8, UInt8, UInt8)] = [
    (255, 0, 0), (0, 255, 0), (0, 0, 255), (255, 255, 0), (0, 255, 255), (255, 0, 255),
    (255, 255, 255), (128, 128, 128), (64, 64, 64), (200, 100, 50), (40, 180, 90), (230, 180, 150),
]
var seconds = 30.0
var origin = (x: 40.0, y: 30.0)
var cell = 90
var columns = 4
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let flag = arguments.removeFirst()
    guard !arguments.isEmpty else { break }
    let value = arguments.removeFirst()
    switch flag {
    case "--seconds": seconds = Double(value) ?? seconds
    case "--cell": cell = Int(value) ?? cell
    case "--columns": columns = max(1, Int(value) ?? columns)
    case "--origin":
        let parts = value.split(separator: ",").compactMap { Double($0) }
        if parts.count == 2 { origin = (parts[0], parts[1]) }
    default: break
    }
}

let rowsPerBlock = (colours.count + columns - 1) / columns

/// One block of the chart: every colour, its numbers said to be `space`'s.
func block(space: CGColorSpace) -> CGImage {
    let width = cell * columns
    let height = cell * rowsPerBlock
    let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    let pixels = context.data!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
        for x in 0..<width {
            let index = (y / cell) * columns + x / cell
            let (red, green, blue) = index < colours.count ? colours[index] : (0, 0, 0)
            let pixel = pixels + (y * width + x) * 4
            pixel[0] = blue; pixel[1] = green; pixel[2] = red; pixel[3] = 255
        }
    }
    return context.makeImage()!
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screen = NSScreen.main!.frame
let width = Double(cell * columns)
let blockHeight = Double(cell * rowsPerBlock)
let height = blockHeight * 2
let window = NSWindow(
    contentRect: NSRect(x: origin.x, y: screen.height - origin.y - height, width: width, height: height),
    styleMask: .borderless, backing: .buffered, defer: false)
window.level = .floating
window.backgroundColor = .black
let view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
view.wantsLayer = true
let blocks: [(String, CGColorSpace)] = [
    ("sRGB", CGColorSpace(name: CGColorSpace.sRGB)!),
    ("P3", CGColorSpace(name: CGColorSpace.displayP3)!),
]
for (index, entry) in blocks.enumerated() {
    let layer = CALayer()
    // Layers are laid out from the bottom: the first block is the upper one.
    layer.frame = CGRect(x: 0, y: height - Double(index + 1) * blockHeight, width: width, height: blockHeight)
    layer.contentsGravity = .resize
    layer.magnificationFilter = .nearest
    layer.contents = block(space: entry.1)
    view.layer!.addSublayer(layer)
    for (number, colour) in colours.enumerated() {
        let x = Int(origin.x) + (number % columns) * cell + cell / 2
        let y = Int(origin.y) + index * Int(blockHeight) + (number / columns) * cell + cell / 2
        print("\(entry.0)\t\(colour.0),\(colour.1),\(colour.2)\t\(x)\t\(y)")
    }
}
print("screen colour space: \(NSScreen.main!.colorSpace?.localizedName ?? "?")")
fflush(stdout)
window.contentView = view
window.orderFrontRegardless()
DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { exit(0) }
app.run()
