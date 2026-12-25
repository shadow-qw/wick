import AppKit
import SwiftUI

enum WickPalette {
  private static func dynamic(light: NSColor, dark: NSColor) -> Color {
    Color(nsColor: NSColor(name: nil) { appearance in
      appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
    })
  }

  private static func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1.0) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: a)
  }

  /// Brand foreground accent (classic macOS blue)
  static let accent = dynamic(
    light: srgb(0.039, 0.376, 0.878), // #0A60E0
    dark: srgb(0.302, 0.639, 1.000)   // #4DA3FF
  )

  /// Solid brand fill suitable behind `.white` text
  static let accentFill = dynamic(
    light: srgb(0.071, 0.404, 0.902), // #1267E6
    dark: srgb(0.145, 0.478, 0.957)   // #257AF4
  )

  /// Popover hover card subtle translucent tint fill
  static let cardHoverFill = dynamic(
    light: srgb(0.071, 0.404, 0.902, 0.06),
    dark: srgb(0.302, 0.639, 1.000, 0.10)
  )

  /// Popover hover card hairline border stroke
  static let cardHoverBorder = dynamic(
    light: srgb(0.071, 0.404, 0.902, 0.20),
    dark: srgb(0.302, 0.639, 1.000, 0.28)
  )

  /// Daily & hourly usage bars
  static let chartBar = dynamic(
    light: srgb(0.290, 0.565, 0.886), // #4A90E2
    dark: srgb(0.255, 0.490, 0.796)   // #417DCB
  )

  /// Normal quota progress fill (cool teal, distinct from amber warning)
  static let quotaNormal = dynamic(
    light: srgb(0.118, 0.494, 0.549), // #1E7E8C
    dark: srgb(0.231, 0.718, 0.780)   // #3BB7C7
  )

  /// Healthy / pace indicator green
  static let paceGreen = dynamic(
    light: srgb(0.090, 0.533, 0.286), // #178849
    dark: srgb(0.220, 0.839, 0.490)   // #38D67D
  )

  /// Warning semantic color
  static let warning = dynamic(
    light: srgb(0.788, 0.416, 0.035), // #C96A09
    dark: srgb(0.961, 0.620, 0.176)   // #F59E2D
  )

  /// Critical semantic color
  static let critical = dynamic(
    light: srgb(0.808, 0.169, 0.169), // #CE2B2B
    dark: srgb(0.949, 0.361, 0.361)   // #F25C5C
  )

  /// Reasoning token accent purple
  static let thinkingPurple = dynamic(
    light: srgb(0.427, 0.259, 0.851), // #6D42D9
    dark: srgb(0.639, 0.494, 0.980)   // #A37EFA
  )

  /// Card background surface
  static let surfaceCard = dynamic(
    light: NSColor.controlBackgroundColor,
    dark: srgb(0.133, 0.141, 0.161)   // #222429
  )

  /// Right detail pane canvas background
  static let surfaceCanvas = dynamic(
    light: srgb(0.961, 0.961, 0.969), // #F5F5F7
    dark: srgb(0.086, 0.090, 0.106)   // #16171B
  )

  /// Card border stroke
  static let surfaceBorder = dynamic(
    light: NSColor.black.withAlphaComponent(0.08),
    dark: NSColor.white.withAlphaComponent(0.11)
  )

  /// Subtle inset / pill background
  static let surfaceSubtle = dynamic(
    light: NSColor.black.withAlphaComponent(0.045),
    dark: NSColor.white.withAlphaComponent(0.075)
  )

  /// Progress bar track background
  static let trackBackground = dynamic(
    light: NSColor.black.withAlphaComponent(0.09),
    dark: NSColor.white.withAlphaComponent(0.14)
  )

  /// Sidebar selected row background
  static let sidebarSelected = dynamic(
    light: srgb(0.071, 0.404, 0.902, 0.11),
    dark: srgb(0.302, 0.639, 1.000, 0.18)
  )

  /// Empty heatmap cell background
  static let heatmapEmpty = dynamic(
    light: NSColor.black.withAlphaComponent(0.06),
    dark: NSColor.white.withAlphaComponent(0.08)
  )

  static func heatmapColor(level: Double) -> Color {
    let clamped = min(1.0, max(0.0, level))
    if clamped <= 0 { return heatmapEmpty }
    let alpha = 0.22 + 0.78 * clamped
    return dynamic(
      light: srgb(0.071, 0.404, 0.902, alpha),
      dark: srgb(0.282, 0.608, 0.996, alpha)
    )
  }

  static func color(hex: String?) -> Color? {
    guard var s = hex?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
    if s.hasPrefix("#") { s.removeFirst() }
    if s.count == 3 {
      s = s.map { "\($0)\($0)" }.joined()
    }
    guard s.count == 6, let value = UInt64(s, radix: 16) else { return nil }
    let r = Double((value >> 16) & 0xFF) / 255.0
    let g = Double((value >> 8) & 0xFF) / 255.0
    let b = Double(value & 0xFF) / 255.0
    return Color(red: r, green: g, blue: b)
  }
}
