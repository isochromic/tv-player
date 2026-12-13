import Foundation

/// The two ways the iPhone/Mac app can play a stream.
/// - `apple`: AVPlayer. Best battery life, picture in picture, AirPlay. HLS and MP4 only.
/// - `ffmpeg`: AetherEngine (FFmpeg reads the stream, Apple's hardware still decodes it).
///   Plays MKV, AVI, raw MPEG-TS, DTS and the odd IPTV streams AVPlayer refuses.
public enum PlaybackEngine: String, Codable, CaseIterable, Sendable {
    case apple
    case ffmpeg

    public var title: String {
        switch self {
        case .apple: return "Apple"
        case .ffmpeg: return "AetherEngine"
        }
    }
}

/// Settings > Player > Video engine.
public enum EngineMode: String, Codable, CaseIterable, Sendable {
    /// AVPlayer first, the FFmpeg engine when AVPlayer can't open the stream or keeps failing.
    case automatic
    /// Every stream goes to the FFmpeg engine.
    case ffmpegFirst
    /// AVPlayer only (how Kroma worked before the engine).
    case appleOnly

    public var title: String {
        switch self {
        case .automatic: return "Automatic (Apple, then AetherEngine)"
        case .ffmpegFirst: return "AetherEngine first"
        case .appleOnly: return "Apple only"
        }
    }
}

/// Decides which engine plays a stream, and when to give up on AVPlayer.
/// Pure rules, so they are unit-tested; PlayerModel does the playing.
public enum EnginePlanner {
    /// File types AVPlayer opens. A URL with no extension counts as playable: we can't tell before trying.
    public static let appleTypes: Set<String> = ["m3u8", "m3u", "mp4", "m4v", "mov", "mp3", "m4a", "aac"]

    public static func appleCanOpen(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext.isEmpty || appleTypes.contains(ext)
    }

    /// The engines to try for this stream, best first.
    public static func order(for url: URL, mode: EngineMode, ffmpegAvailable: Bool) -> [PlaybackEngine] {
        guard ffmpegAvailable else { return [.apple] }
        switch mode {
        case .appleOnly: return [.apple]
        case .ffmpegFirst: return [.ffmpeg, .apple]
        case .automatic:
            // MKV, AVI, raw .ts: AVPlayer would only fail, so don't make the viewer wait for it.
            return appleCanOpen(url) ? [.apple, .ffmpeg] : [.ffmpeg]
        }
    }

    /// AVFoundation / CoreMedia errors that mean "AVPlayer can't play this kind of stream"
    /// (as opposed to a dropped connection, which is worth retrying on AVPlayer).
    public static let formatErrors: [String: Set<Int>] = [
        "AVFoundationErrorDomain": [
            -11828, // file format not recognized
            -11829, // failed to parse the file
            -11833, // no decoder for this codec
            -11821, // decode failed
            -11853, // failed to parse
        ],
        "CoreMediaErrorDomain": [
            -12847, // unsupported media type
            -12642, // playlist couldn't be parsed
            -12906, // no decoder / unsupported codec in the stream
        ],
    ]

    /// `errors` = the error and its underlying errors, as (domain, code) pairs.
    public static func isFormatError(_ errors: [(domain: String, code: Int)]) -> Bool {
        errors.contains { formatErrors[$0.domain]?.contains($0.code) == true }
    }
}
