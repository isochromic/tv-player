import Foundation

/// Channel logos that are too dark to see on Kroma's dark logo tiles (CBS's black eye, Adult Swim, DIY...).
/// The iPhone guide draws such a logo in white instead (Alex, Dec 2026: "only when the logo doesn't pass AA").
/// AA for graphics (WCAG 1.4.11, non-text contrast) is 3:1, so a logo fails when most of its visible pixels
/// are under 3:1 against the tile. Logos with their own solid background are left alone: they carry
/// their own backdrop, and a white silhouette of them would be a plain white box.
public enum LogoContrast {
    /// WCAG AA for graphics.
    public static let minimumRatio = 3.0

    /// The guide's logo tile: white at 8% over Kroma's near-black background (about #222529).
    public static let tileLuminance = relativeLuminance(r: 0x22, g: 0x25, b: 0x29)

    /// WCAG relative luminance of an sRGB color (0...255 channels).
    public static func relativeLuminance(r: UInt8, g: UInt8, b: UInt8) -> Double {
        func lin(_ c: UInt8) -> Double {
            let s = Double(c) / 255
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    public static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// True when the logo should be drawn white. `rgba` is width × height × 4 bytes, premultiplied or not
    /// (pixels under half opacity are skipped, so either works for this rule).
    /// - A logo that is mostly opaque (under 10% see-through pixels) has its own background: never changed.
    /// - Otherwise it fails when fewer than half of its visible pixels reach 3:1 against the tile.
    public static func needsLightVersion(rgba: [UInt8], premultiplied: Bool = true,
                                         background: Double = tileLuminance) -> Bool {
        let count = rgba.count / 4
        guard count > 0 else { return false }
        var visible = 0, passing = 0
        for i in 0..<count {
            let a = rgba[i * 4 + 3]
            guard a >= 128 else { continue }
            visible += 1
            var r = rgba[i * 4], g = rgba[i * 4 + 1], b = rgba[i * 4 + 2]
            if premultiplied && a < 255 {
                let f = 255 / Double(a)
                r = UInt8(min(255, Double(r) * f)); g = UInt8(min(255, Double(g) * f)); b = UInt8(min(255, Double(b) * f))
            }
            if contrast(relativeLuminance(r: r, g: g, b: b), background) >= minimumRatio { passing += 1 }
        }
        guard visible > 0 else { return false }
        let seeThrough = Double(count - visible) / Double(count)
        guard seeThrough >= 0.10 else { return false }
        return Double(passing) / Double(visible) < 0.5
    }
}

extension ChannelSearch {
    /// The channel's name without a provider's country tag: "EN| Hallmark Movies" -> "Hallmark Movies",
    /// "|US| ESPN" -> "ESPN", "UK: BBC One" -> "BBC One". Only "|", ":" and "]" count as the tag's end here
    /// ("CNN - Live" keeps its name). Names without a tag come back as they are.
    public static func withoutPrefix(_ name: String) -> String {
        var s = Substring(name.trimmingCharacters(in: .whitespaces))
        while let f = s.first, "|[(".contains(f) { s = s.dropFirst() }
        let tag = s.prefix { $0.isLetter || $0.isNumber }
        guard (2...4).contains(tag.count) else { return name }
        var rest = s.dropFirst(tag.count)
        while rest.first == " " { rest = rest.dropFirst() }
        guard let sep = rest.first, "|:]".contains(sep) else { return name }
        let out = rest.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: " |:]-"))
        return out.isEmpty ? name : out
    }
}
