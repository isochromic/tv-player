import Foundation

/// Splits a big top-level JSON array into its elements as bytes arrive, so a 50 MB movie list
/// never has to sit in memory (or be decoded) all at once.
///
/// Feed it chunks of any size; it hands back each complete element's bytes. Text inside strings
/// (brackets, commas, escaped quotes) is handled. Anything that isn't an array yields nothing and
/// sets `notAnArray` (providers answer errors with an object).
public struct JSONArrayStreamer {
    private var element: [UInt8] = []
    private var depth = 0
    private var inString = false
    private var escaped = false
    private var started = false
    public private(set) var finished = false
    public private(set) var notAnArray = false

    public init() {}

    private static let open: UInt8 = 0x5B      // [
    private static let close: UInt8 = 0x5D     // ]
    private static let openObj: UInt8 = 0x7B   // {
    private static let closeObj: UInt8 = 0x7D  // }
    private static let quote: UInt8 = 0x22     // "
    private static let backslash: UInt8 = 0x5C // \
    private static let comma: UInt8 = 0x2C     // ,

    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 }

    /// Feeds bytes; `emit` gets each complete element.
    public mutating func feed<C: Collection>(_ bytes: C, emit: (Data) -> Void) where C.Element == UInt8 {
        if finished || notAnArray { return }
        for b in bytes {
            if !started {
                if Self.isSpace(b) { continue }
                if b == 0xEF || b == 0xBB || b == 0xBF { continue } // byte-order mark
                if b == Self.open { started = true; continue }
                notAnArray = true
                return
            }
            if inString {
                element.append(b)
                if escaped { escaped = false }
                else if b == Self.backslash { escaped = true }
                else if b == Self.quote { inString = false }
                continue
            }
            switch b {
            case Self.quote:
                inString = true
                element.append(b)
            case Self.openObj, Self.open:
                depth += 1
                element.append(b)
            case Self.closeObj:
                depth -= 1
                element.append(b)
            case Self.close:
                if depth == 0 {
                    flush(emit)
                    finished = true
                    return
                }
                depth -= 1
                element.append(b)
            case Self.comma where depth == 0:
                flush(emit)
            default:
                if depth == 0 && element.isEmpty && Self.isSpace(b) { continue }
                element.append(b)
            }
        }
    }

    private mutating func flush(_ emit: (Data) -> Void) {
        // Trim trailing whitespace left between an element and the comma.
        while let last = element.last, Self.isSpace(last) { element.removeLast() }
        if !element.isEmpty { emit(Data(element)) }
        element.removeAll(keepingCapacity: true)
    }

    /// Joins elements back into one array, for decoding a batch in a single JSONDecoder call.
    public static func array(of elements: [Data]) -> Data {
        var out = Data([open])
        out.reserveCapacity(elements.reduce(2) { $0 + $1.count + 1 })
        for (i, e) in elements.enumerated() {
            if i > 0 { out.append(comma) }
            out.append(e)
        }
        out.append(close)
        return out
    }
}
