import XCTest
@testable import OrkaCore

final class LogoContrastTests: XCTestCase {
    /// A 10×10 logo: `ink` pixels of one color, the rest transparent (or `fill` for an opaque logo).
    private func logo(ink: (UInt8, UInt8, UInt8), inkPixels: Int, fill: (UInt8, UInt8, UInt8)? = nil) -> [UInt8] {
        var out: [UInt8] = []
        for i in 0..<100 {
            if i < inkPixels { out += [ink.0, ink.1, ink.2, 255] }
            else if let f = fill { out += [f.0, f.1, f.2, 255] }
            else { out += [0, 0, 0, 0] }
        }
        return out
    }

    func testBlackLogoOnTransparentFails() {
        XCTAssertTrue(LogoContrast.needsLightVersion(rgba: logo(ink: (10, 10, 10), inkPixels: 40)))
    }

    func testNavyLogoFails() {
        XCTAssertTrue(LogoContrast.needsLightVersion(rgba: logo(ink: (0x24, 0x30, 0x6b), inkPixels: 40)))
    }

    func testBrightLogoPasses() {
        XCTAssertFalse(LogoContrast.needsLightVersion(rgba: logo(ink: (0xd8, 0xb7, 0x40), inkPixels: 40)))
        XCTAssertFalse(LogoContrast.needsLightVersion(rgba: logo(ink: (0x2b, 0x6f, 0xe0), inkPixels: 40)))
    }

    func testOpaqueLogoIsLeftAlone() {
        // A dark logo on its own solid background: drawing it white would make a white box.
        XCTAssertFalse(LogoContrast.needsLightVersion(rgba: logo(ink: (10, 10, 10), inkPixels: 40, fill: (20, 20, 20))))
    }

    func testEmptyImage() {
        XCTAssertFalse(LogoContrast.needsLightVersion(rgba: []))
        XCTAssertFalse(LogoContrast.needsLightVersion(rgba: logo(ink: (0, 0, 0), inkPixels: 0)))
    }

    func testThreeToOneBoundary() {
        // Mid grey (#777) is just over 3:1 on the tile, #555 is under.
        XCTAssertFalse(LogoContrast.needsLightVersion(rgba: logo(ink: (0x77, 0x77, 0x77), inkPixels: 40)))
        XCTAssertTrue(LogoContrast.needsLightVersion(rgba: logo(ink: (0x55, 0x55, 0x55), inkPixels: 40)))
    }

    func testWithoutPrefix() {
        XCTAssertEqual(ChannelSearch.withoutPrefix("EN| Hallmark Movies"), "Hallmark Movies")
        XCTAssertEqual(ChannelSearch.withoutPrefix("|US| ESPN"), "ESPN")
        XCTAssertEqual(ChannelSearch.withoutPrefix("UK: BBC One"), "BBC One")
        XCTAssertEqual(ChannelSearch.withoutPrefix("A&E"), "A&E")
        XCTAssertEqual(ChannelSearch.withoutPrefix("AMC"), "AMC")
        XCTAssertEqual(ChannelSearch.withoutPrefix("CNN - Live"), "CNN - Live")
    }
}
