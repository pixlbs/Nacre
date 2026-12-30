import GhosttyKit
import SwiftUI

/// The app's colors, derived from the user's Ghostty config.
@MainActor
final class Theme: ObservableObject {
    static let shared = Theme()
    static let followKey = "followGhostty"
    static let colorTagsKey = "colorTags"

    struct Colors: Equatable {
        var background = NSColor(srgbRed: 0.157, green: 0.173, blue: 0.204, alpha: 1)
        var foreground = NSColor.white
        var green = NSColor.systemGreen
        var yellow = NSColor.systemOrange
        var blue = NSColor.controlAccentColor
        /// Red, green, yellow, blue, magenta, cyan.
        var hues: [NSColor] = [.systemRed, .systemGreen, .systemYellow, .systemBlue, .systemPurple, .systemTeal]
    }

    @Published private(set) var colors = Colors()
    @Published var follows = UserDefaults.standard.object(forKey: followKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(follows, forKey: Self.followKey) }
    }

    @Published var colorsTags = UserDefaults.standard.object(forKey: colorTagsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(colorsTags, forKey: Self.colorTagsKey) }
    }

    func update(from config: ghostty_config_t) {
        var new = Colors()
        new.background = color("background", in: config) ?? new.background
        new.foreground = color("foreground", in: config) ?? new.foreground
        var palette = ghostty_config_palette_s()
        let key = "palette"
        if ghostty_config_get(config, &palette, key, UInt(key.utf8.count)) {
            withUnsafeBytes(of: palette.colors) { raw in
                let list = raw.bindMemory(to: ghostty_config_color_s.self)
                new.green = NSColor(list[2])
                new.yellow = NSColor(list[3])
                new.blue = NSColor(list[4])
                new.hues = (1...6).map { NSColor(list[$0]) }
            }
        }
        if new != colors { colors = new }
    }

    private func color(_ key: String, in config: ghostty_config_t) -> NSColor? {
        var value = ghostty_config_color_s()
        guard ghostty_config_get(config, &value, key, UInt(key.utf8.count)) else { return nil }
        return NSColor(value)
    }

    // MARK: Shades. Nil or the system style when not following Ghostty.

    var isDark: Bool { colors.background.luminance < 0.5 }
    var scheme: ColorScheme? { follows ? (isDark ? .dark : .light) : nil }
    var text: Color? { follows ? Color(nsColor: colors.foreground) : nil }
    var tint: Color? { follows ? Color(nsColor: colors.blue) : nil }
    var connected: Color { follows ? Color(nsColor: colors.green) : .green }
    var warning: Color { follows ? Color(nsColor: colors.yellow) : .orange }

    var problem: Color { follows ? Color(nsColor: colors.hues[0]) : .red }

    /// Behind a message about a problem.
    var problemBar: AnyShapeStyle {
        AnyShapeStyle(follows ? shade(colors.hues[0], isDark ? 0.25 : 0.15) : Color.red.opacity(0.15))
    }

    /// Text on top of `tint`.
    var onTint: Color { follows && colors.blue.luminance > 0.55 ? .black : .white }

    /// Main surface: the same color as the terminal.
    var base: Color? { follows ? Color(nsColor: colors.background) : nil }
    /// One step back from the terminal: sidebar and title bar.
    var recessed: Color? { follows ? shade(.black, isDark ? 0.18 : 0.05) : nil }
    var bar: AnyShapeStyle { recessed.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.bar) }
    /// Tags, the search field and the active tab.
    var raised: AnyShapeStyle {
        follows ? AnyShapeStyle(shade(colors.foreground, 0.12)) : AnyShapeStyle(.quaternary)
    }

    /// Row under the pointer. Fainter than a selected row.
    var hover: Color { follows ? Color(nsColor: colors.foreground).opacity(0.06) : .primary.opacity(0.05) }

    /// Folder names. Mixed, not faded: `.secondary` is too faint on many themes.
    var heading: Color { follows ? shade(colors.foreground, 0.88) : .primary }
    /// Addresses under host names.
    var detail: Color { follows ? shade(colors.foreground, 0.7) : .secondary }

    /// Fill and text of a tag. The tint stays light, so the text stays readable.
    func tag(_ name: String, active: Bool = false) -> (fill: AnyShapeStyle, text: AnyShapeStyle) {
        guard colorsTags else {
            return active ? (AnyShapeStyle(.tint), AnyShapeStyle(onTint)) : (raised, AnyShapeStyle(.primary))
        }
        let hue = Self.hue(for: name, in: follows ? colors.hues : Colors().hues)
        if active {
            return (AnyShapeStyle(Color(nsColor: hue)), AnyShapeStyle(hue.luminance > 0.5 ? Color.black : .white))
        }
        let fill = follows ? shade(hue, isDark ? 0.38 : 0.25) : Color(nsColor: hue).opacity(0.25)
        return (AnyShapeStyle(fill), AnyShapeStyle(.primary))
    }

    /// Depends only on the name, so a tag keeps its color when others come and
    /// go. Environments get fixed colors, and nothing else is red or yellow.
    private static func hue(for name: String, in hues: [NSColor]) -> NSColor {
        let name = name.lowercased()
        switch name {
        case "prod", "production", "live": return hues[0]
        case "stg", "stag", "staging", "test": return hues[2]
        case "pre", "preprod", "acc", "acceptance":
            return hues[0].blended(withFraction: 0.5, of: hues[2]) ?? hues[2]
        case "dev", "development", "local": return hues[1]
        default:
            let violet = hues[3].blended(withFraction: 0.5, of: hues[4]) ?? hues[4]
            let choices = [hues[1], hues[3], hues[4], hues[5], violet]
            // FNV-1a: Swift's own hash differs on every launch.
            let hash = name.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
            return choices[Int((hash ^ (hash >> 16)) % UInt32(choices.count))]
        }
    }

    private func shade(_ other: NSColor, _ amount: CGFloat) -> Color {
        Color(nsColor: colors.background.blended(withFraction: amount, of: other) ?? colors.background)
    }
}

extension NSColor {
    convenience init(_ color: ghostty_config_color_s) {
        self.init(srgbRed: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255,
                  blue: CGFloat(color.b) / 255, alpha: 1)
    }

    /// Perceived brightness from 0 to 1.
    var luminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 0 }
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
    }
}

/// Colors a whole window or sheet.
struct Themed: ViewModifier {
    @ObservedObject private var theme = Theme.shared

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(theme.follows ? .hidden : .automatic)
            .foregroundStyle(theme.text ?? .primary)
            .tint(theme.tint)
            .background { if let base = theme.base { base.ignoresSafeArea() } }
            .toolbarBackground(theme.recessed.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.bar), for: .windowToolbar)
            .toolbarBackground(theme.follows ? .visible : .automatic, for: .windowToolbar)
            .preferredColorScheme(theme.scheme)
    }
}

extension View {
    func themed() -> some View { modifier(Themed()) }
}
