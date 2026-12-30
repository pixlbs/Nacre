import CoreText
import SwiftUI

// Small touches from Pixel UI (github.com/pixlbs/pixel-ui). Colors stay the
// Ghostty theme's.

/// Pixel art: every character except "." is one square, colored by position.
struct PixelArt: View {
    let rows: [String]
    let pixel: CGFloat
    let color: (_ x: Int, _ y: Int) -> Color

    var body: some View {
        Canvas { context, _ in
            for (y, row) in rows.enumerated() {
                for (x, cell) in row.enumerated() where cell != "." {
                    let square = CGRect(x: CGFloat(x) * pixel, y: CGFloat(y) * pixel, width: pixel, height: pixel)
                    context.fill(Path(square), with: .color(color(x, y)))
                }
            }
        }
        .frame(width: CGFloat(rows[0].count) * pixel, height: CGFloat(rows.count) * pixel)
        .accessibilityHidden(true)
    }
}

/// The shell from the app icon (app/Icon/Nacre.svg), in the same colors.
struct Shell: View {
    let pixel: CGFloat

    private static let rows = [
        "....#####....", "..#########..", ".###########.", "#############", "#############", "#############",
        ".###########.", "..#########..", "...#######...", "....#####....", "..#########..",
    ]
    private static let sheen: [SIMD3<Double>] = [
        [214, 120, 160], [138, 120, 208], [74, 136, 204], [66, 168, 144], [222, 168, 92],
    ]

    var body: some View { PixelArt(rows: Self.rows, pixel: pixel, color: Self.color) }

    private static func color(_ x: Int, _ y: Int) -> Color {
        if y == rows.count - 1 { return mix(sheen(at: Double(x) / 12.5), [40, 40, 90], 0.3) }
        // Ribs fan out from the hinge at the bottom.
        let angle = atan2(Double(x) - 6, 10.8 - Double(y)) / .pi + 0.5
        return mix(sheen(at: angle * 1.1 - 0.05), [255, 255, 255], Int(angle * 11) % 2 == 1 ? 0.42 : 0.08)
    }

    private static func sheen(at position: Double) -> SIMD3<Double> {
        let t = (position - position.rounded(.down)) * Double(sheen.count - 1)
        let i = Int(t)
        return sheen[i] + (sheen[min(i + 1, sheen.count - 1)] - sheen[i]) * (t - Double(i))
    }

    private static func mix(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ amount: Double) -> Color {
        let c = (a + (b - a) * amount) / 255
        return Color(.sRGB, red: c.x, green: c.y, blue: c.z)
    }
}

/// Sidebar group: a folder that opens, or a page for a config file.
struct GroupIcon: View {
    let isFile: Bool
    let open: Bool
    @ObservedObject private var theme = Theme.shared

    private static let closed = ["###.....", "########", "........", "########", "########", "########", "########"]
    private static let opened = ["###.....", "#######.", "#.......", "#.######", "#.######", "#.#####.", "#######."]
    private static let file = [".#####..", ".#...##.", ".#....#.", ".#.##.#.", ".#....#.", ".#.##.#.", ".######."]

    var body: some View {
        PixelArt(rows: isFile ? Self.file : open ? Self.opened : Self.closed, pixel: 2) { _, _ in
            theme.tint ?? .accentColor
        }
    }
}

/// The app name with the shell in front, set like Pixel UI's `ui-topbar h1`.
struct AppName: View {
    var size: CGFloat = 30

    var body: some View {
        HStack(spacing: size * 0.4) {
            Shell(pixel: (size / 7.5).rounded())
            Text("Nacre").font(Self.font(size)).tracking(size * -0.03)
        }
        .accessibilityElement(children: .combine)
    }

    private static let registered: Bool = {
        guard let url = Bundle.main.url(forResource: "unbounded-latin", withExtension: "woff2") else { return false }
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
    }()

    private static func font(_ size: CGFloat) -> Font {
        registered ? .custom("Unbounded", fixedSize: size).weight(.bold) : .system(size: size, weight: .bold)
    }
}

/// Pixel UI's `ui-state` marks: filled when connected, split on a problem, and
/// half filled while connecting. The shape carries the meaning, so it works
/// without color.
struct StateMark: View {
    let state: SessionState
    @ObservedObject private var theme = Theme.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if state == .connecting && !reduceMotion {
                // Like `ui-busy`: the filled half jumps left and right.
                TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0), by: 0.5)) { timeline in
                    half(right: Int((timeline.date.timeIntervalSinceReferenceDate * 2).rounded()) % 2 == 1)
                }
            } else if state.isProgress {
                half(right: false)
            } else {
                result
            }
        }
        .frame(width: 10, height: 10)
        .accessibilityLabel(state.label)
    }

    private func half(right: Bool) -> some View {
        Canvas { context, size in
            let color = GraphicsContext.Shading.color(theme.tint ?? .accentColor)
            let square = CGRect(origin: .zero, size: size)
            context.stroke(Path(square.insetBy(dx: 0.75, dy: 0.75)), with: color, lineWidth: 1.5)
            context.fill(Path(CGRect(x: right ? size.width / 2 : 0, y: 0, width: size.width / 2, height: size.height)), with: color)
        }
    }

    private var result: some View {
        Canvas { context, size in
            guard state != .connected else {
                return context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(theme.connected))
            }
            let part = size.width * 0.4
            for x in [0, size.width - part] {
                for y in [0, size.height - part] {
                    context.fill(Path(CGRect(x: x, y: y, width: part, height: part)), with: .color(theme.problem))
                }
            }
        }
    }
}
