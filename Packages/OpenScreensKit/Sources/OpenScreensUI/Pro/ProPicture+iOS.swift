#if os(iOS)
import SwiftUI

/// The picture on ``ProPage``: a Mac at work, and the same desktop on the
/// phone or the iPad in front of it, whichever this is, both as live as High
/// Performance is. In a terminal something is being done, a film plays with
/// its sound, and the pointer goes from one to the other, on both screens at
/// once.
///
/// Drawn, not filmed: nobody's desktop is in it, and no Mac but this one.
struct ProPicture: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var isOnPad = UIDevice.current.userInterfaceIdiom == .pad

    private static let macScreen = CGSize(width: 226, height: 141)
    private static let phoneScreen = CGSize(width: 60, height: 124)
    private static let padScreen = CGSize(width: 128, height: 96)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            // Any moment does for whoever wants nothing to move.
            let time = reduceMotion ? 5.2 : timeline.date.timeIntervalSinceReferenceDate
            ZStack(alignment: .bottomTrailing) {
                VStack(spacing: 0) {
                    screen(time, isPhone: false, bezel: 5, radius: 12)
                        .frame(width: Self.macScreen.width, height: Self.macScreen.height)
                    Rectangle()
                        .fill(Color(white: 0.62))
                        .frame(width: 38, height: 12)
                    Capsule()
                        .fill(Color(white: 0.8))
                        .frame(width: 82, height: 4)
                }
                .padding(.trailing, isOnPad ? 64 : 30)
                Group {
                    if isOnPad {
                        screen(time, isPhone: false, bezel: 4.5, radius: 10)
                            .frame(width: Self.padScreen.width, height: Self.padScreen.height)
                    } else {
                        screen(time, isPhone: true, bezel: 3, radius: 14)
                            .overlay(alignment: .top) {
                                Capsule()
                                    .fill(.black)
                                    .frame(width: 16, height: 4.5)
                                    .padding(.top, 6.5)
                            }
                            .frame(width: Self.phoneScreen.width, height: Self.phoneScreen.height)
                    }
                }
                .shadow(color: .black.opacity(0.35), radius: 9, y: 3)
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }

    private func screen(_ time: TimeInterval, isPhone: Bool, bezel: CGFloat, radius: CGFloat) -> some View {
        ZStack {
            Wallpaper(time: time)
            Canvas { context, size in
                DrawnDesktop(time: time, isPhone: isPhone).draw(in: context, size: size)
            }
        }
        .clipShape(.rect(cornerRadius: radius - bezel, style: .continuous))
        .padding(bezel)
        .background(Color(red: 0.05, green: 0.06, blue: 0.09), in: .rect(cornerRadius: radius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        }
    }
}

private struct Wallpaper: View {
    let time: TimeInterval

    var body: some View {
        MeshGradient(
            width: 3, height: 3,
            points: [
                [0, 0], [drift(0), 0], [1, 0],
                [0, drift(1.1)], [drift(2.3), drift(3.7)], [1, drift(4.4)],
                [0, 1], [drift(5.2), 1], [1, 1],
            ],
            colors: [
                Color(red: 0.10, green: 0.20, blue: 0.70), Color(red: 0.45, green: 0.22, blue: 0.88),
                Color(red: 0.95, green: 0.30, blue: 0.58),
                Color(red: 0.05, green: 0.58, blue: 0.90), Color(red: 0.62, green: 0.36, blue: 0.96),
                Color(red: 1.00, green: 0.54, blue: 0.32),
                Color(red: 0.08, green: 0.80, blue: 0.74), Color(red: 0.22, green: 0.50, blue: 0.98),
                Color(red: 0.99, green: 0.79, blue: 0.36),
            ])
    }

    private func drift(_ phase: Double) -> Float {
        0.5 + 0.2 * Float(sin(time * 0.6 + phase))
    }
}

/// What is on the desktop at a moment: a terminal, a film and the pointer.
/// On a phone they are one above the other, as the desktop is that High
/// Performance makes for one held upright.
private struct DrawnDesktop {
    let time: TimeInterval
    let isPhone: Bool

    /// How long it takes until everything begins again.
    private static let round: TimeInterval = 9
    private var progress: Double { time.truncatingRemainder(dividingBy: Self.round) / Self.round }

    func draw(in context: GraphicsContext, size: CGSize) {
        if !isPhone { menuBar(context, size) }
        dock(context, size)
        let terminal = isPhone
            ? CGRect(x: 4, y: size.height * 0.13, width: size.width - 8, height: size.height * 0.40)
            : CGRect(x: size.width * 0.06, y: size.height * 0.15, width: size.width * 0.50, height: size.height * 0.58)
        let film = isPhone
            ? CGRect(x: 4, y: size.height * 0.57, width: size.width - 8, height: size.height * 0.27)
            : CGRect(x: size.width * 0.47, y: size.height * 0.32, width: size.width * 0.47, height: size.height * 0.46)
        self.terminal(context, terminal)
        self.film(context, film)
        pointer(context, from: terminal, to: film)
    }

    private func fill(_ context: GraphicsContext, _ rect: CGRect, radius: CGFloat, _ color: Color) {
        context.fill(Path(roundedRect: rect, cornerRadius: radius, style: .continuous), with: .color(color))
    }

    private func menuBar(_ context: GraphicsContext, _ size: CGSize) {
        context.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: 7)), with: .color(.white.opacity(0.22)))
        for (index, width) in [CGFloat(4), 11, 8, 9, 7].enumerated() {
            fill(
                context, CGRect(x: 6 + CGFloat(index) * 14, y: 2.5, width: width, height: 2), radius: 1,
                .white.opacity(0.85))
        }
        for index in 0..<3 {
            fill(
                context, CGRect(x: size.width - 12 - CGFloat(index) * 9, y: 2.5, width: 5, height: 2), radius: 1,
                .white.opacity(0.75))
        }
    }

    private func dock(_ context: GraphicsContext, _ size: CGSize) {
        let colors: [Color] = [.cyan, .orange, .mint, .pink, .yellow, .indigo, .teal]
        let count = isPhone ? 4 : colors.count
        let side: CGFloat = isPhone ? 7 : 9
        let width = CGFloat(count) * (side + 3) + 3
        let bar = CGRect(x: (size.width - width) / 2, y: size.height - side - 9, width: width, height: side + 6)
        fill(context, bar, radius: 5, .white.opacity(0.3))
        for index in 0..<count {
            fill(
                context,
                CGRect(x: bar.minX + 3 + CGFloat(index) * (side + 3), y: bar.minY + 3, width: side, height: side),
                radius: side * 0.28, colors[index].opacity(0.95))
        }
    }

    private func window(_ context: GraphicsContext, _ rect: CGRect, _ color: Color) {
        var shadowed = context
        shadowed.addFilter(.shadow(color: .black.opacity(0.35), radius: 5, y: 2.5))
        fill(shadowed, rect, radius: 5, color)
        for (index, dot) in [Color.red, .yellow, .green].enumerated() {
            context.fill(
                Path(ellipseIn: CGRect(x: rect.minX + 5 + CGFloat(index) * 5.5, y: rect.minY + 4, width: 3.4, height: 3.4)),
                with: .color(dot.opacity(0.9)))
        }
    }

    /// Lines that are written one after the other, as something is worked on.
    private func terminal(_ context: GraphicsContext, _ rect: CGRect) {
        window(context, rect, Color(red: 0.08, green: 0.09, blue: 0.13).opacity(0.95))
        let lines: [[(CGFloat, Color)]] = [
            [(0.10, .green), (0.42, .white.opacity(0.85))],
            [(0.62, .white.opacity(0.42))],
            [(0.08, .cyan), (0.52, .white.opacity(0.42))],
            [(0.08, .cyan), (0.34, .white.opacity(0.42)), (0.20, .orange)],
            [(0.10, .green), (0.26, .white.opacity(0.85))],
            [(0.70, .white.opacity(0.42))],
            [(0.08, .mint), (0.44, .mint.opacity(0.8))],
        ]
        let left = rect.minX + 6
        let room = rect.width - 12
        let top = rect.minY + 12
        let step = min(8, (rect.height - 15) / CGFloat(lines.count))
        // The last fifth of a round shows what came of it.
        var written = CGFloat(min(progress / 0.8, 1)) * CGFloat(lines.count)
        for (row, line) in lines.enumerated() where written > 0 {
            let share = min(written, 1)
            written -= 1
            let y = top + CGFloat(row) * step
            let length = line.reduce(0) { $0 + $1.0 + 0.04 }
            var x: CGFloat = 0
            for (width, color) in line {
                let shown = min(width, max(0, length * share - x))
                if shown > 0 {
                    fill(
                        context, CGRect(x: left + x * room, y: y, width: shown * room, height: 2.6), radius: 1.3,
                        color)
                }
                x += width + 0.04
            }
            if share < 1 || (row == lines.count - 1 && Int(time * 2).isMultiple(of: 2)) {
                context.fill(
                    Path(CGRect(x: left + min(length * share, 1) * room, y: y - 0.7, width: 2.4, height: 4)),
                    with: .color(.white.opacity(0.9)))
            }
        }
    }

    /// A film with its sound.
    private func film(_ context: GraphicsContext, _ rect: CGRect) {
        window(context, rect, Color(white: 0.97))
        let picture = CGRect(
            x: rect.minX + 3, y: rect.minY + 10.5, width: rect.width - 6, height: rect.height - 13.5)
        let frame = Path(roundedRect: picture, cornerRadius: 3.5, style: .continuous)
        context.fill(frame, with: .linearGradient(
            Gradient(colors: [
                Color(red: 0.99, green: 0.60, blue: 0.30), Color(red: 0.93, green: 0.27, blue: 0.50),
                Color(red: 0.35, green: 0.20, blue: 0.62),
            ]),
            startPoint: CGPoint(x: picture.midX, y: picture.minY), endPoint: CGPoint(x: picture.midX, y: picture.maxY)))
        var inside = context
        inside.clip(to: frame)
        // The sun goes down behind the hills, as long as a round is.
        let sun = picture.height * 0.42
        inside.fill(
            Path(ellipseIn: CGRect(
                x: picture.midX - sun / 2 + picture.width * 0.16, y: picture.minY + picture.height * (0.08 + 0.36 * progress),
                width: sun, height: sun)),
            with: .color(Color(red: 1, green: 0.90, blue: 0.62)))
        for (height, color, phase) in [
            (0.52, Color(red: 0.42, green: 0.18, blue: 0.50), 0.0), (0.38, Color(red: 0.17, green: 0.10, blue: 0.32), 2.1),
        ] {
            var hills = Path()
            hills.move(to: CGPoint(x: picture.minX, y: picture.maxY))
            for step in 0...20 {
                let x = Double(step) / 20
                let y = height + 0.07 * sin(x * 7 + phase + time * 0.35)
                hills.addLine(to: CGPoint(
                    x: picture.minX + CGFloat(x) * picture.width, y: picture.maxY - CGFloat(y) * picture.height))
            }
            hills.addLine(to: CGPoint(x: picture.maxX, y: picture.maxY))
            hills.closeSubpath()
            inside.fill(hills, with: .color(color))
        }
        let bars = isPhone ? 9 : 17
        let width = min(3, (picture.width - 10) / CGFloat(bars) * 0.55)
        let gap = (picture.width - 10) / CGFloat(bars)
        for index in 0..<bars {
            let height = 1.5 + picture.height * 0.24 * loudness(of: index)
            fill(
                inside,
                CGRect(
                    x: picture.minX + 5 + CGFloat(index) * gap, y: picture.maxY - 4 - height, width: width, height: height),
                radius: width / 2, .white.opacity(0.92))
        }
    }

    private func loudness(of index: Int) -> CGFloat {
        CGFloat(abs(sin(time * 3.1 + Double(index) * 0.9) * sin(time * 1.7 + Double(index) * 0.45)))
    }

    /// Goes from the terminal to the film and back.
    private func pointer(_ context: GraphicsContext, from terminal: CGRect, to film: CGRect) {
        let way = CGFloat((1 - cos(progress * 2 * .pi)) / 2)
        let eased = way * way * (3 - 2 * way)
        let start = CGPoint(x: terminal.minX + terminal.width * 0.62, y: terminal.minY + terminal.height * 0.72)
        let end = CGPoint(x: film.minX + film.width * 0.68, y: film.minY + film.height * 0.52)
        let point = CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
        var shadowed = context
        shadowed.addFilter(.shadow(color: .black.opacity(0.55), radius: 1.2, y: 0.6))
        var arrow = context.resolve(Image(systemName: "cursorarrow"))
        arrow.shading = .color(.white)
        let height: CGFloat = isPhone ? 9 : 12
        shadowed.draw(arrow, in: CGRect(x: point.x, y: point.y, width: height * 0.7, height: height))
    }
}

#Preview {
    VStack(spacing: 20) {
        ProPicture(isOnPad: false)
        ProPicture(isOnPad: true)
    }
    .padding(40)
    .background(Color(red: 0.19, green: 0.25, blue: 0.75), in: .rect(cornerRadius: 26))
}
#endif
