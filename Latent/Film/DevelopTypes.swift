import CoreImage
import CoreLocation
import ImageIO
import UIKit

enum AspectRatio: String, CaseIterable, Identifiable, Codable {
    case r3x2 = "3:2", r4x3 = "4:3", r1x1 = "1:1", r16x9 = "16:9", pano = "65:24"
    var id: String { rawValue }
    var label: String { self == .pano ? "XPAN" : rawValue }    // not "PANO": that's the stitching mode
    /// Long side divided by short side.
    var longOverShort: CGFloat {
        switch self {
        case .r3x2: 3.0 / 2.0
        case .r4x3: 4.0 / 3.0
        case .r1x1: 1
        case .r16x9: 16.0 / 9.0
        case .pano: 65.0 / 24.0
        }
    }
    var next: AspectRatio {
        let all = Self.allCases; return all[(all.firstIndex(of: self)! + 1) % all.count]
    }
}

/// The lab scanner the roll went through.
enum ScannerLook: String, CaseIterable, Identifiable, Codable {
    case frontier, noritsu
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

enum FrameStyle: String, CaseIterable, Identifiable, Codable {
    case none, white, black, film
    var id: String { rawValue }
    var label: String { self == .film ? "35mm" : rawValue.capitalized }
}

/// Portrait lens characters for depth blur.
enum PortraitLens: String, CaseIterable, Identifiable, Codable {
    case classic, bubble, swirl
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Small deterministic RNG (SplitMix64): the same photo always gets the same dust and light leak.
struct SeededRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    /// Uniform in 0..<1.
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func range(_ r: ClosedRange<Double>) -> Double { r.lowerBound + (r.upperBound - r.lowerBound) * unit() }
}

/// Everything about how a frame is printed except the stock. Saved beside each negative so it can be re-developed.
struct DevelopOptions: Codable {
    var exposure: Double = 0        // extra EV applied in post (simulator only; device uses the sensor)
    var aspect: AspectRatio? = .r3x2      // nil keeps the full frame (imports)
    var grainAmount: Double = 1     // user multiplier 0…2
    var halation = true
    var flare = true                // legacy on/off (older recipes)
    var flareAmount: Double? = nil  // 0 = off, 1 = full strength; nil = use `flare`
    var flareStrength: Double { flareAmount ?? (flare ? 1 : 0) }
    var dateStamp = false
    var frame: FrameStyle = .none
    var date = Date()
    /// True when the source was a RAW decode (real highlight data above 1.0).
    var sceneReferred = false
    /// Development push (+) or pull (−) in stops, chosen after the fact.
    var pushPull: Double? = nil
    /// How strongly the stock's look is applied: 0 = neutral print, 1 = full look.
    var strength: Double? = nil
    /// RAW frames: per-channel gains that undo the camera's white balance back to daylight (what daylight film
    /// would have seen). Used by physical stocks; nil for processed sources.
    var lightCast: [Double]? = nil
    /// The camera's flash fired for this frame.
    var flashFired: Bool? = nil
    /// How the negative file is encoded (see `NegativeCodec`); nil = the original 1/8-exposure format.
    var negativeFormat: Int? = nil
    /// Where the crop sits along its free direction: −1 … 1 (nil/0 = centred). +1 is the top for a frame cropped
    /// top-to-bottom and the right for one cropped side-to-side. Only moves the frame — never zooms or rotates.
    var cropShift: Double? = nil
    /// Develop large RAWs at full resolution (48MP) instead of ~12MP.
    var fullResolution: Bool? = nil
    /// Process Zero: one unmerged sensor frame, developed without noise reduction (its own noise is the grain).
    var processZero: Bool? = nil
    /// A copy of the user's own stock this frame was printed on, so re-developing it later uses the same stock even
    /// after that stock is edited or deleted (built-in stocks are looked up by id).
    var customStock: CustomStock? = nil
    /// The capture's ISO (from its metadata), so grain can back off where the sensor's own noise already shows.
    var iso: Double? = nil
    /// How bright the scene really was, as EV at ISO 100 (from the capture's shutter, aperture and ISO), so a film
    /// stock can be exposed like a real film camera would have been in that light. nil: unknown (older frames).
    var sceneEV: Double? = nil
    /// The capture's shutter time in seconds (a deliberately slow one is given to the film camera too).
    var shutter: Double? = nil
    /// CRISP detail: half the stock's lens softness and colour fringing, for a sharper, modern-scan look.
    var crisp: Bool? = nil
    /// How expired the film was (0…1): fogged blacks, faded contrast, a colour shift and coarser grain.
    var expired: Double? = nil
    /// Scanner character; nil = a plain scan.
    var scanner: ScannerLook? = nil
    /// Light leak strength (0…1); nil = none.
    var lightLeak: Double? = nil
    /// Dust specks and hairline scratches from the "scan".
    var dust: Bool? = nil
    /// Portrait blur (needs a depth map saved with the frame); nil = off.
    var portraitLens: PortraitLens? = nil
    var blurAmount: Double? = nil      // 0…1
    var focusDepth: Double? = nil      // 0 far … 1 near, in the frame's normalised depth

    /// Fixed per frame, so dust and leaks come out the same every time it's developed.
    var seed: UInt64 { UInt64(abs(date.timeIntervalSince1970 * 1000)) }
}

enum FrameSource {
    case raw(Data, hint: String? = nil)   // ProRAW DNG or a camera RAW; `hint` is its type (e.g. com.nikon.raw-image)
    case processed(Data)    // HEIC/JPEG from the camera pipeline
    case image(CIImage, sceneReferred: Bool = false)   // simulator test scene / test input
}

struct CapturedFrame {
    let source: FrameSource
    private let captureMetadata: [String: Any]
    let flashFired: Bool
    let location: CLLocation?
    /// A ready-made normalised depth map (tests / simulator); otherwise depth is read from the photo data.
    var depth: CIImage?
    /// One unmerged Bayer RAW frame (Process Zero) rather than Apple's multi-frame ProRAW.
    var singleFrame = false

    init(source: FrameSource, metadata: [String: Any], flashFired: Bool = false, location: CLLocation? = nil, depth: CIImage? = nil) {
        self.source = source
        self.captureMetadata = metadata
        self.flashFired = flashFired
        self.location = location
        self.depth = depth
    }

    /// Capture metadata, plus GPS when location tagging is on.
    var metadata: [String: Any] {
        var m = captureMetadata
        if let location, m[kCGImagePropertyGPSDictionary as String] == nil {
            m[kCGImagePropertyGPSDictionary as String] = location.exifGPS
        }
        return m
    }

    var originalData: Data? {
        switch source {
        case .raw(let d, _), .processed(let d): d
        case .image: nil
        }
    }
}

struct DevelopResult {
    let jpeg: Data
    let negative: Data
    let options: DevelopOptions
    /// Normalised depth map (8-bit grey PNG, near = white), when the capture had one.
    var depth: Data? = nil
    /// What goes to Photos instead of the JPEG: a HEIC whose Photographic Style can be changed in Photos, and for
    /// portraits an unblurred one with the depth, so Photos' Portrait controls work on it. nil: the JPEG goes.
    var photosCopy: Data? = nil
}

extension DevelopOptions {
    /// The stock to re-develop a frame on: its own saved copy first (so later edits to that stock don't change old
    /// frames), else the stock with that id (built-in, or a custom one still around). nil means it's gone.
    static func resolveStock(stockID: String, recipe: DevelopOptions) -> FilmStock? {
        if let snap = recipe.customStock, snap.id == stockID { return snap.stock }
        return FilmStock.with(id: stockID)
    }
}

enum DarkroomError: LocalizedError {
    case decode, render, encode, missingStock
    var errorDescription: String? {
        switch self {
        case .missingStock: "This frame's stock was deleted, so it can't be re-developed as it was. Pick another stock in FILM."
        case .decode: "Couldn't read the photo."
        case .render: "Couldn't develop the photo."
        case .encode: "Couldn't save the photo."
        }
    }
}
