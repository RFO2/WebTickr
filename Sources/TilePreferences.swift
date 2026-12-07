import AppKit
import SwiftUI

enum TileFont: String, CaseIterable, Identifiable, Codable {
    case system = "SF Pro"
    case rounded = "SF Rounded"
    case terminal = "Terminal Mono"
    case serif = "Serif"

    var id: String { rawValue }

    var design: Font.Design {
        switch self {
        case .system: .default
        case .rounded: .rounded
        case .terminal: .monospaced
        case .serif: .serif
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "System", "SF Pro": self = .system
        case "Rounded", "SF Rounded": self = .rounded
        case "Terminal Mono": self = .terminal
        case "Serif": self = .serif
        default: self = .system
        }
    }
}

struct RGBColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }
    var luminance: Double { 0.2126 * red + 0.7152 * green + 0.0722 * blue }

    init(_ red: Double, _ green: Double, _ blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(_ color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        self.init(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
    }
}

enum TilePreset: String, CaseIterable, Identifiable {
    case midnightGlass = "Midnight Glass"
    case frostedLight = "Frosted Light"
    case obsidianPro = "Obsidian Pro"
    case terminalMint = "Terminal Mint"

    var id: String { rawValue }

    var glass: Bool {
        switch self {
        case .midnightGlass, .frostedLight: true
        case .obsidianPro, .terminalMint: false
        }
    }

    var glassOpacity: Double {
        switch self {
        case .midnightGlass: 0.72
        case .frostedLight: 0.78
        case .obsidianPro: 0.94
        case .terminalMint: 0.90
        }
    }

    var font: TileFont {
        switch self {
        case .midnightGlass, .obsidianPro: .system
        case .frostedLight: .rounded
        case .terminalMint: .terminal
        }
    }

    var background: RGBColor {
        switch self {
        case .midnightGlass: RGBColor(0.08, 0.09, 0.12)
        case .frostedLight: RGBColor(0.96, 0.97, 0.98)
        case .obsidianPro: RGBColor(0.06, 0.06, 0.07)
        case .terminalMint: RGBColor(0.035, 0.082, 0.12)
        }
    }

    var foreground: RGBColor {
        switch self {
        case .midnightGlass: RGBColor(0.96, 0.97, 0.99)
        case .frostedLight: RGBColor(0.11, 0.12, 0.14)
        case .obsidianPro: RGBColor(0.95, 0.95, 0.97)
        case .terminalMint: RGBColor(0.87, 0.94, 0.98)
        }
    }
}

struct TileSettings: Codable, Equatable {
    static let minWidth: Double = 300
    static let maxWidth: Double = 740
    static let minHeight: Double = 150
    static let maxHeight: Double = 520

    var glass = true
    private var glassOpacityValue: Double?

    var glassOpacity: Double {
        get { min(1, max(0, glassOpacityValue ?? 0.72)) }
        set { glassOpacityValue = min(1, max(0, newValue)) }
    }
    var font = TileFont.system
    var background = RGBColor(0.08, 0.09, 0.12)
    var foreground = RGBColor(0.96, 0.97, 0.99)
    var width: Double = 360
    var height: Double = 196
    var locked = false
    private var resizeLock: Bool?
    private var hideDockIconValue: Bool?
    private var showMenuBarCountValue: Bool?
    private var refreshIntervalValue: Int?

    var resizingLocked: Bool {
        get { resizeLock ?? locked }
        set { resizeLock = newValue }
    }

    var hideDockIcon: Bool {
        get { hideDockIconValue ?? false }
        set { hideDockIconValue = newValue }
    }

    var showMenuBarCount: Bool {
        get { showMenuBarCountValue ?? false }
        set { showMenuBarCountValue = newValue }
    }

    /// Refresh cadence in seconds (default 5 minutes).
    var refreshIntervalSeconds: Int {
        get {
            let raw = refreshIntervalValue ?? 300
            return [60, 300, 900, 1800].contains(raw) ? raw : 300
        }
        set { refreshIntervalValue = [60, 300, 900, 1800].contains(newValue) ? newValue : 300 }
    }

    var size: NSSize { NSSize(width: width, height: height) }

    mutating func setSize(_ size: NSSize) {
        width = min(Self.maxWidth, max(Self.minWidth, size.width.rounded()))
        height = min(Self.maxHeight, max(Self.minHeight, size.height.rounded()))
    }

    mutating func apply(_ preset: TilePreset) {
        glass = preset.glass
        glassOpacity = preset.glassOpacity
        font = preset.font
        background = preset.background
        foreground = preset.foreground
    }
}

@MainActor final class TilePreferences: ObservableObject {
    private static let key = "WebTickrAppearance"
    @Published var settings: TileSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings) {
                UserDefaults.standard.set(data, forKey: Self.key)
            }
        }
    }

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        settings = data.flatMap { try? JSONDecoder().decode(TileSettings.self, from: $0) } ?? TileSettings()
        settings.setSize(settings.size)
        settings.resizingLocked = settings.resizingLocked
    }

    func setColor(_ color: Color, at keyPath: WritableKeyPath<TileSettings, RGBColor>) {
        guard let rgb = RGBColor(color) else { return }
        settings[keyPath: keyPath] = rgb
    }
}
