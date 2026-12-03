import AppKit
import SwiftUI

enum TileFont: String, CaseIterable, Identifiable, Codable {
    case terminal = "Terminal Mono"
    case system = "System"
    case rounded = "Rounded"
    case serif = "Serif"

    var id: String { rawValue }

    var design: Font.Design {
        switch self {
        case .terminal: .monospaced
        case .system: .default
        case .rounded: .rounded
        case .serif: .serif
        }
    }
}

struct RGBColor: Codable, Equatable {
    var red: Double
    var green: Double
    var blue: Double

    var color: Color { Color(red: red, green: green, blue: blue) }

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

struct TileSettings: Codable, Equatable {
    static let minWidth: Double = 300
    static let maxWidth: Double = 740
    static let minHeight: Double = 150
    static let maxHeight: Double = 480

    var glass = false
    private var glassOpacityValue: Double?

    var glassOpacity: Double {
        get { min(1, max(0, glassOpacityValue ?? 0.65)) }
        set { glassOpacityValue = min(1, max(0, newValue)) }
    }
    var font = TileFont.terminal
    var background = RGBColor(0.035, 0.082, 0.12)
    var foreground = RGBColor(0.87, 0.94, 0.98)
    var width: Double = 344
    var height: Double = 164
    var locked = false
    private var resizeLock: Bool?

    var resizingLocked: Bool {
        get { resizeLock ?? locked }
        set { resizeLock = newValue }
    }

    var size: NSSize { NSSize(width: width, height: height) }

    mutating func setSize(_ size: NSSize) {
        width = min(Self.maxWidth, max(Self.minWidth, size.width.rounded()))
        height = min(Self.maxHeight, max(Self.minHeight, size.height.rounded()))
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
