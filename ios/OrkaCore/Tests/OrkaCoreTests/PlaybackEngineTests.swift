import XCTest
@testable import OrkaCore

final class PlaybackEngineTests: XCTestCase {
    private let hls = URL(string: "http://host:8080/live/u/p/123.m3u8")!
    private let ts = URL(string: "http://host:8080/live/u/p/123.ts")!
    private let mkv = URL(string: "http://host:8080/movie/u/p/9.mkv")!
    private let bare = URL(string: "http://example.com/stream")!

    func testAutomaticTriesAppleFirstForHLS() {
        XCTAssertEqual(EnginePlanner.order(for: hls, mode: .automatic, ffmpegAvailable: true), [.apple, .ffmpeg])
        XCTAssertEqual(EnginePlanner.order(for: bare, mode: .automatic, ffmpegAvailable: true), [.apple, .ffmpeg])
    }

    func testAutomaticSkipsAppleForFormatsItCantOpen() {
        XCTAssertEqual(EnginePlanner.order(for: mkv, mode: .automatic, ffmpegAvailable: true), [.ffmpeg])
        XCTAssertEqual(EnginePlanner.order(for: ts, mode: .automatic, ffmpegAvailable: true), [.ffmpeg])
    }

    func testModesAndMissingEngine() {
        XCTAssertEqual(EnginePlanner.order(for: mkv, mode: .appleOnly, ffmpegAvailable: true), [.apple])
        XCTAssertEqual(EnginePlanner.order(for: hls, mode: .ffmpegFirst, ffmpegAvailable: true), [.ffmpeg, .apple])
        XCTAssertEqual(EnginePlanner.order(for: mkv, mode: .automatic, ffmpegAvailable: false), [.apple])
    }

    func testFormatErrors() {
        XCTAssertTrue(EnginePlanner.isFormatError([(domain: "AVFoundationErrorDomain", code: -11828)]))
        XCTAssertTrue(EnginePlanner.isFormatError([
            (domain: "AVFoundationErrorDomain", code: -11800),
            (domain: "CoreMediaErrorDomain", code: -12847),
        ]))
        // A dropped connection is not a format problem: AVPlayer retries it.
        XCTAssertFalse(EnginePlanner.isFormatError([(domain: "NSURLErrorDomain", code: -1005)]))
        XCTAssertFalse(EnginePlanner.isFormatError([]))
    }
}
