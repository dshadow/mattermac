import Foundation

/// An opaque sRGB color stored as `#RRGGBB` text in user settings.
public struct HexColor: Equatable, Hashable, Sendable {
  public var red: UInt8
  public var green: UInt8
  public var blue: UInt8

  public init(red: UInt8, green: UInt8, blue: UInt8) {
    self.red = red
    self.green = green
    self.blue = blue
  }

  /// Converts unit components, clamping each to `0...1`.
  public init(unitRed red: Double, unitGreen green: Double, unitBlue blue: Double) {
    func byte(_ value: Double) -> UInt8 {
      guard value.isFinite else { return 0 }
      return UInt8((min(max(value, 0), 1) * 255).rounded())
    }
    self.init(red: byte(red), green: byte(green), blue: byte(blue))
  }

  /// Parses `#RRGGBB` or `RRGGBB`, ignoring case and surrounding whitespace.
  public init?(hex: String) {
    var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.hasPrefix("#") { text.removeFirst() }
    guard text.count == 6, text.allSatisfy(\.isHexDigit), let value = UInt32(text, radix: 16)
    else { return nil }
    self.init(
      red: UInt8((value >> 16) & 0xFF), green: UInt8((value >> 8) & 0xFF),
      blue: UInt8(value & 0xFF))
  }

  /// Uppercase `#RRGGBB`.
  public var hex: String {
    "#"
      + [red, green, blue].map { byte in
        let digits = String(byte, radix: 16, uppercase: true)
        return digits.count == 1 ? "0" + digits : digits
      }.joined()
  }

  public var unitRed: Double { Double(red) / 255 }
  public var unitGreen: Double { Double(green) / 255 }
  public var unitBlue: Double { Double(blue) / 255 }
}
