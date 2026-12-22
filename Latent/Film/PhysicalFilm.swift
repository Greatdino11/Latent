import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// A film stock simulated from its physics rather than tuned by eye: Kodak Gold 200 from its datasheet (spectral
/// sensitivities, characteristic curves, dye spectra), developed with interlayer and edge effects, then scanned the
/// way a minilab scans negatives. The model lives in tools/film (Python); it bakes lookup tables and constants into
/// Latent/Film/Physical, and this type runs the rest on the GPU with built-in filters:
///
///   scene light ─ lens flare, lens blur, halation ─▶ table A ─▶ log exposure per layer
///   ─ light spread in each layer, development cross-talk and edge effects, grain ─▶ table S ─▶ what the scanner
///   reads ─ the lab's colour correction, auto level, scanner optics and sharpening ─▶ table C (per scanner style)
///   ─▶ the scan
struct PhysicalFilm {
    struct Constants: Decodable {
        let lutDimension: Int, scanDimension: Int, curveDimension: Int
        let sceneMax: Double
        let logH: [Double], scanDensity: [Double]
        let toe: Double, shoulder: Double
        let gamma: [Double], dmin: [Double], dRef: [Double]
        let interimage: [[Double]]
        let interimageReachMicrons: Double, adjacencyReachMicrons: Double, adjacency: Double
        let halation: [Double], halationReachMicrons: Double, lensFlare: Double
        let lensGlow: Double?, lensGlowMicrons: Double?   // an old lens's soft glow around bright light
        let sunLensMicrons: Double?                       // the same blur in good daylight, fitted to the scans' own sharpness
        let lampSurfaceGlow: Double?                      // the same under a lamp: 1 = lit walls and desks glow like lights
        let sunGlow: Double?                              // share of the glows that lit surfaces (not lamps) keep in good daylight
        let highlightBoost: Double?                       // how much brighter clipped lights really were (for glows)
        let underSaturationLoss: Double?                  // colour lost per stop of underexposure (thin negatives scan muddy)
        let shadowWarmth: Double?                         // share of warm colour left in the deepest shadows
        let warmSaturationLoss: Double?                   // colour lost under warm lamplight (its blue layer is starved)
        let underGrainGain: Double?                       // extra grain per stop of underexposure (thin negatives)
        let skyHold: Double?                              // backlit frames: how much of the subject's lift a bright sky is spared (0-1)
        let greyGreen: Double?                            // daylight: share of a green tinge taken out of near-greys (0-1)
        let skyPale: Double?                              // daylight: how much of a bright blue's extra strength fades as it lightens (0-1)
        let skyToneMost: Double?                          // the most cloud tone `skyTone` may add or take (share of white)
        let sunBoost: Double?                             // share of `highlightBoost` a sun glint gets in good daylight
        let plainHold: Double?                            // asked past real grain: how much of the first half step plain, mid-dark areas leave out (0-1)
        let grainMost: Double?                            // the most a thin negative can raise the grain to (× real grain)
        let grainColourMost: Double?                      // past this much grain (× real) its colour stops growing
        let rollVariation: [Double]?                      // per-frame lab drift, density: [amber-blue, green-magenta]
        let labKeepWarm: Double?                          // share of a warm light's red-blue cast the lab leaves in
        let midFloor: Double?                         // scan luminance a well-lit frame's median is brought up to
        let liftToe: Double?                          // scan luminance below which that lift fades out (deep shadows stay down)
        let vibrance: Double?                         // daylight: extra chroma for muted colours, none for strong ones
        let highlightWarmth: Double?                  // daylight: b* added to pale near-greys (cream, not blue-grey)
        let highlightTarget: Double?           // L* the brightest areas of a daylight print head for
        let lampHighlight: [Double]?           // the same two (target, share) under a warm lamp
        let highlightRaise: Double?            // share of the way there they are brought (at most 9 L*)
        let lampRolloff: [Double]?             // under a lamp: scene light (x the negative's unit) where highlights start to ease, and the power past it
        let paperWhite: Double?                // L* of blank white: real scans stop short of 100
        let redDensity: Double?                // how much darker and warmer strong reds print (1 = fitted to scans)
        let lampWhites: Double?                // under a lamp, how much of its colour pale things lose
        let lampRed: Double?                   // under a lamp, how far olive shadows and mid-tones turn back to brown
        let lampShadowWarmth: Double?          // `shadowWarmth` under a lamp, where scans keep much more of it
        let lampGold: Double?                  // lamp light turns from orange to gold as it brightens
        let skyTurn: Double?                   // degrees that daylight blues turn from violet toward cyan
        let dayShadowCool: Double?             // b* taken off near-grey daylight shadows: lit by blue sky, they print less warm
        let dayGold: Double?                   // `lampGold` in daylight
        let lampOrangeDensity: Double?                    // strong oranges under a lamp: darker (L* 44, the model 47) and a little richer
        let lampGoldTop: Double?, lampUmber: Double?     // extra `lampGold` above L* 65; pull toward red-brown below L* 45
        let lampGlow: Double?                  // extra colour in bright lamp light
        let lampContrast: Double?              // `midContrast` under a lamp
        let greenTurn: Double?                 // degrees that foliage turns from yellow toward green
        let greenCalm: Double?                 // share of foliage's colour above chroma 22 taken away
        let castFade: Double?                         // lamplight: share of the yellow cast taken out of dark near-greys
        let midContrast: Double?                      // extra contrast through the print's mid-tones
        let skyCap: Double?                           // scan luminance the brightest tenth of a frame may reach
        let printGain: Double?                        // the roll's one scan gain for a normally exposed frame
        let denseWarm: Double?                        // daylight: b* given back to near-greys of an over-exposed (dense) negative
        let skyFringe: Double?                        // daylight: share of the blue outline taken off things against a white sky
        let skyMatch: Double?                         // share of the nearby open sky's own tint that a calmed outline takes
        let fringeReach: Double?                      // µm on film: how far from open sky outlines are calmed (1200 without it)
        let twigDepth: Double?                        // daylight: L* taken off thin dark things against a white sky
        let leafTurn: Double?                         // degrees that leaves (not dry grass) turn further toward blue-green
        let skinTurn: Double?                         // daylight: degrees that skin turns from pink toward gold
        let skinCalm: Double?                         // daylight: share of skin's colour above chroma 22 taken away
        let skyWeakTurn: Double?                      // daylight: degrees that weak blues turn further from violet toward cyan
        let pineTurn: Double?                         // daylight: degrees that yellow-greens (pines, lawns) turn toward green
        let twigBlue: Double?                         // daylight: share of a blue sky's colour taken off dark things against it
        let skyTone: Double?                          // daylight: how much of the clouds' light and dark is brought back in pale skies
        let midLiftMax: Double?                       // most the mid-tone lift may brighten the low mids (4)
        let printLatitude: Double?                    // stops the frame's own content may move it either way
        let labLatitude: Double?                      // density the frame's own colours may move the lab's correction
        let lensMicrons: Double, layerMicrons: [Double], scannerMicrons: Double, scanPixelMicrons: Double
        let sharpen: Double
        let grainRMS: Double, grainCloudMicrons: Double
        let grainShared: Double, grainFloor: Double, grainPower: Double, grainFade: Double
        let grainScanGain: [[Double]]          // [microns per pixel, how the scanner's blur and sharpening scale grain]
        let grainTextureMicrons: Double?       // pixel size of the real-grain texture (cut from lab scans)
        let grainTextureGain: Double?          // its strength against the fitted model's (calibrated on the output)
        let grainColourAxes: [Double]?         // the colour part's strength along green-magenta and along red-blue (1, 1 = as cut)
        let whiteGrain: Double?                // grain left in paper white, against the mid-tones' (added after the print's cap)
        let grainUneven: [Double]?             // [how much the grain's strength wanders from place to place, over how many microns]
        let grainColour: [[Double]]?           // [L* of the print, colour in the texture grain there]: 1 as cut from the scans
        let grainColourLight: [Double]?        // `grainColour` times this under a lamp, and in daylight
        let grainTone: [[Double]]?             // [L* of the print, grain strength there] (texture grain only)
        let labAmount: Double
        let scanGamma: [Double]
        struct Style: Decodable { let contrast: Double; let white: Double }
        let whiteTarget: Double, whitePercentile: Double, blackTarget: Double, blackPercentile: Double
        let styles: [String: Style]
        let curveLogH: [Double], curveDensity: [[Double]]
        struct Test: Decodable { let scene: [Double]; let print: [Double] }
        let tests: [Test]

        var grainTonePeak: Double { max(1e-6, grainTone?.map { $0[1] }.max() ?? 1) }
        var grainColourPeak: Double { max(1e-6, grainColour?.map { $0[1] }.max() ?? 1) * grainTonePeak * max(1, grainColourLight?.max() ?? 1) }
        /// Grain (× real) once the thin negative's share is added to what was asked for.
        func grainStrength(asked: Double, underexposure: Double) -> Double {
            let thin = asked * (1 + (underGrainGain ?? 0) * min(2, max(0, underexposure)))
            return min(thin, max(asked, grainMost ?? .infinity))
        }
        /// Share of the grain a plain, mid-dark area keeps: with nothing in the picture to sit in, grain past the film's own reads as
        /// noise laid on top (a bedroom wall at 1.5). All of it up to real strength, and only the first half step past it is held back.
        func plainGrain(asked: Double) -> Double { 1 - (plainHold ?? 0) * min(max(asked - 1, 0), 0.5) / max(asked, 1) }
        /// Share of the grain's colour to keep at this strength: scaled up with the rest it turns to red, green and magenta specks.
        func grainColourKept(_ grain: Double) -> Double { min(1, (grainColourMost ?? .infinity) / max(grain, 1e-6)) }
        /// Grain strength where the print has this luminance (0–1), from `grainTone`.
        func grainStrength(luminance y: Double) -> Double { Self.byTone(grainTone, y) }
        /// Strength of the grain's colour there: its own share on top of the grain's strength.
        func grainColourStrength(luminance y: Double) -> Double { grainStrength(luminance: y) * Self.byTone(grainColour, y) }

        /// A [[L*, value]] table read at a luminance (0–1); 1 without a table.
        private static func byTone(_ table: [[Double]]?, _ y: Double) -> Double {
            guard let t = table, let first = t.first, let last = t.last else { return 1 }
            let y = min(1, max(0, y)), l = 116 * (y > 0.008856 ? cbrt(y) : 7.787 * y + 16.0 / 116) - 16
            if l <= first[0] { return first[1] }
            for i in 1..<t.count where l <= t[i][0] {
                return t[i - 1][1] + (t[i][1] - t[i - 1][1]) * (l - t[i - 1][0]) / (t[i][0] - t[i - 1][0])
            }
            return last[1]
        }
    }

    let c: Constants
    let lutA: Data, lutS: Data
    let lutC: [String: Data]               // per scanner style: frontier, noritsu, plain
    /// Real grain from lab scans (unit std per channel, encoded 128 + 32·g), tiled at its true size; nil: generated.
    var grainTexture: CIImage? = nil

    /// The stocks that have a physical model, by resource name.
    static func load(_ name: String, bundle: Bundle = .main) -> PhysicalFilm? {
        cache.withLock { cache in
            if let f = cache[name] { return f }
            func data(_ file: String, _ ext: String) -> Data? {
                bundle.url(forResource: file, withExtension: ext).flatMap { try? Data(contentsOf: $0) }
            }
            guard let json = data(name, "json"), let c = try? JSONDecoder().decode(Constants.self, from: json),
                  let a = data(name, "lutA"), let s = data(name, "lutS") else { return nil }
            var curves: [String: Data] = [:]
            for style in c.styles.keys { curves[style] = data("\(name)-\(style)", "lutC") }
            guard curves["frontier"] != nil else { return nil }
            var f = PhysicalFilm(c: c, lutA: a, lutS: s, lutC: curves)
            if c.grainTextureMicrons != nil, let url = bundle.url(forResource: "\(name)-grain", withExtension: "png"),
               let tex = CIImage(contentsOf: url, options: [.colorSpace: NSNull()]) {
                let e = tex.extent
                f.grainTexture = tex.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            }
            cache[name] = f
            return f
        }
    }
    private static let cache = Locked<[String: PhysicalFilm]>([:])

    /// Develops and scans `scene` (scene-linear light, grey card = 0.18). `micronsPerPixel`: how much of a 35 mm
    /// frame one pixel covers (36 mm / long side), which sets the physical size of blur, halation, edge effects and
    /// grain. `style`: the scanner (frontier, noritsu, plain). Returns the scan in the working colour space.
    /// `stopAfter` (tests): 1 exposure (logH), 2 development (logH), 3 scanner reading (encoded, grain-free),
    /// 7–9 grain parts.
    func develop(_ scene: CIImage, micronsPerPixel um: Double, grain: Double, seed: UInt64, context: CIContext,
                 style: String = "frontier", labCorrection: Bool = true, autoLevel: Bool = true,
                 chromaNoisePixels: Double = 0, clipLuminance: Double? = nil, underexposure: Double = 0,
                 daylight: Double = 1, lightCast: [Double]? = nil, stopAfter: Int? = nil) -> CIImage {
        // A thin (underexposed) negative is scanned with more gain, so its grain shows more: real Gold 200 night scans
        // hold 2-3× the shadow grain of a full exposure. Grows by `underGrainGain` per stop under, up to two.
        // Stops at `grainMost`: on top of a high grain setting it doubled that too, to 8× real grain.
        let plainKept = c.plainGrain(asked: grain)
        let grain = c.grainStrength(asked: grain, underexposure: underexposure)
        let extent = scene.extent
        var img = scene
        // The camera sensor's colour noise is not light the film would ever see, and film lifts shadows enough to
        // show it as coloured specks: keep the luminance as captured and blur only the colour (rgb − Y) by the
        // noise's size. Film carries little colour detail anyway (dye clouds, the scan's colour resolution).
        if chromaNoisePixels > 0.3 {
            let luma = [0.2126, 0.7152, 0.0722]
            let y = colorMatrix(img, rows: [luma, luma, luma])
            let chroma = add(colorMatrix(y, rows: diag(-1)), onto: img)
            // Colour relative to brightness is what's smoothed: (Y + floor) · blur(chroma / (Y + floor)). Blurring the
            // plain difference let a blown lamp or a lit railing spill its light's yellow onto the pixels beside it, a thin outline.
            // The floor keeps the noise in deep shadows from being divided by next to nothing.
            func over(_ i: CIImage, floor: Double) -> CIImage {
                matrix(i, scale: [1, 1, 1], bias: [floor, floor, floor]).applyingFilter("CIColorClamp", parameters: [
                    "inputMinComponents": CIVector(x: floor, y: floor, z: floor, w: 0), "inputMaxComponents": CIVector(x: 64, y: 64, z: 64, w: 1)])
                    .applyingFilter("CIGammaAdjust", parameters: ["inputPower": -1])
            }
            func times(_ a: CIImage, _ b: CIImage) -> CIImage { a.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: b]) }
            let floor = 0.03, w = over(y, floor: floor)
            let near = blur(times(chroma, w), sigma: chromaNoisePixels, extent: extent)
            img = add(times(near, matrix(y, scale: [1, 1, 1], bias: [floor, floor, floor])), onto: y).cropped(to: extent)
        }

        // Lens flare: light scattered inside the lens lifts the frame by ~1% of its average.
        if c.lensFlare > 0, let mean = average(img, context: context) {
            let k = c.lensFlare
            img = matrix(img, scale: [1 / (1 + k), 1 / (1 + k), 1 / (1 + k)],
                         bias: [k * mean[0] / (1 + k), k * mean[1] / (1 + k), k * mean[2] / (1 + k)])
        }
        // The camera lens: film never sees the phone's pixel-sharp image. In good daylight it is stopped down (f/8-f/11):
        // sharper, and without the veil a wide-open lens spreads from every bright surface. `sunny` fades out by half a
        // stop of underexposure and toward lamplight, where the lens is open and stays soft and glowing.
        let sunny = (1 - min(1, max(0, underexposure) / 0.5)) * min(1, max(0, daylight))
        let lens = c.lensMicrons + ((c.sunLensMicrons ?? c.lensMicrons) - c.lensMicrons) * sunny
        let open = c.lampSurfaceGlow ?? 1, surfaces = open + ((c.sunGlow ?? 1) - open) * sunny        // how much ordinary light joins the glows; small lamps always do
        img = blur(img, sigma: lens / um, extent: extent)
        // A film camera's simple lens spreads a little of all light into a soft glow (spherical aberration and
        // scatter), seen as a bloom around lamps and bright windows. The phone's lens has its own, smaller glow
        // already, so this is the extra that real Gold scans show: energy kept, so only bright edges change.
        // Clipped light: the capture stops at its white, but a bulb or street lamp is often hundreds of times brighter,
        // and film records all of it, so its glows (lens and halation) are far stronger than the clipped pixels alone
        // would make. Small clipped spots (lights) are taken as `highlightBoost` times brighter for the glows only;
        // large clipped areas (a lit wall, white paper) are surfaces, not lights, and are left as they are.
        var light = surfaces < 0.999 ? matrix(img, scale: [surfaces, surfaces, surfaces], bias: [0, 0, 0]) : img
        // In good daylight a small clipped spot is the sun glinting off a car or a wet leaf, through a stopped-down lens: scans show it
        // as a white spark with hardly any glow, where the full boost left an orange blob on every car roof.
        if let full = c.highlightBoost, full > 0, let clip = clipLuminance, clip > 0 {
            let b = full * (1 - (1 - (c.sunBoost ?? 1)) * sunny)
            let start = 0.8 * clip
            let luma = [0.2126, 0.7152, 0.0722].map { $0 / (clip - start) }
            let clipped = clamp01(colorMatrix(img, rows: [luma, luma, luma])
                .applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: -start / (clip - start), y: -start / (clip - start), z: -start / (clip - start), w: 0)]))
            // Share of clipped pixels around each point (~0.6 mm): a lamp is a small spot in the dark; a lit keyboard,
            // wall or page fills its surroundings. Full boost below 8%, none above 25%.
            let share = blur(clipped, sigma: 600 / um, extent: extent)
            let small = clamp01(matrix(share, scale: [-1 / 0.17, -1 / 0.17, -1 / 0.17], bias: [1 + 0.08 / 0.17, 1 + 0.08 / 0.17, 1 + 0.08 / 0.17]))
            // Only compact spots (bulbs, street lights) were far brighter than the phone recorded. A lit white railing,
            // a cable or an edge clips too, but it's a lit surface, not a light: boosting it drew neon outlines. A dot
            // fills 16× less of a 4× wider neighbourhood, a line only 4× less, so the ratio of the two shares tells
            // them apart: full boost below 0.1, none above 0.18.
            let near = blur(clipped, sigma: 150 / um, extent: extent)
            let ratio = share.applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: share, kCIInputImageKey: near])
            let compact = clamp01(matrix(ratio, scale: [-1 / 0.08, -1 / 0.08, -1 / 0.08], bias: [0.18 / 0.08, 0.18 / 0.08, 0.18 / 0.08]))
            let spots = clipped.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: small])
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: compact])
            light = add(matrix(spots, scale: [b * clip, b * clip, b * clip], bias: [0, 0, 0]), onto: light).cropped(to: extent)
        }
        if let g = c.lensGlow, g > 0, let r = c.lensGlowMicrons, r > 0 {
            let spread = blur(light, sigma: r / um, extent: extent)
            img = matrix(add(matrix(spread, scale: [g, g, g], bias: [0, 0, 0]), onto: img),
                         scale: Array(repeating: 1 / (1 + g * surfaces), count: 3), bias: [0, 0, 0])
        }
        // Halation: light through the emulsion reflects off the film base and comes back into the red layer first.
        let h = c.halation
        if h.contains(where: { $0 > 0 }) {
            let red = colorMatrix(light, rows: [[1, 0, 0], [1, 0, 0], [1, 0, 0]])
            let spread = blur(red, sigma: c.halationReachMicrons / um, extent: extent)
            let glow = colorMatrix(spread, rows: [[h[0], 0, 0], [0, h[1], 0], [0, 0, h[2]]])
            img = matrix(add(glow, onto: img), scale: h.map { 1 / (1 + $0 * surfaces) }, bias: [0, 0, 0])
        }

        // Under a lamp the print reached paper white at 4-6x mid grey, though the negative holds tone to 16x: a lit wall or desk near
        // the lamp burnt out flat (23% of lamp photos, 7% of scans). Bright light there is eased toward the film's straight part, by
        // its luminance, so its colour and everything darker stay.
        var unrolled: CIImage?                 // the light before that: the lab sets the frame's brightness from it, or skin beside a lamp printed paler
        // Warm light only: a neutral lamp can't be told from sun coming into a dark room, whose whites this turned grey (lost 0-2 blind).
        let lit = 1 - min(1, max(0, daylight))
        if let roll = c.lampRolloff, roll.count == 2, let clip = clipLuminance, clip > 0, lit > 0.01 {
            let power = 1 - (1 - roll[1]) * lit, knee = roll[0] * clip / 15
            let luma = [0.2126, 0.7152, 0.0722].map { $0 / knee }
            let gain = matrix(colorMatrix(img, rows: [luma, luma, luma]).applyingFilter("CIColorClamp", parameters: [
                    "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0), "inputMaxComponents": CIVector(x: 64, y: 64, z: 64, w: 1)])
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 2]), scale: [1, 1, 1], bias: [1, 1, 1])
                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": (power - 1) / 2])
            unrolled = img
            img = img.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: gain]).cropped(to: extent)
        }

        // Table A: scene light -> log exposure of each layer (spectral: the light's estimated spectrum through
        // Gold 200's measured sensitivities). Input encoded like Latent's negatives: (scene / 16) ^ 0.25.
        let lh0 = c.logH[0], lhR = c.logH[1] - c.logH[0]
        let exposed = { (light: CIImage) -> CIImage in
            matrix(cube(clamp01(light.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -log2(c.sceneMax)]))
                            .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.25]), lutA, c.lutDimension),
                   scale: [lhR, lhR, lhR], bias: [lh0, lh0, lh0])
        }
        var logH = exposed(img)
        // Light spreads sideways inside each layer, the red (deepest) layer most.
        logH = perChannelBlur(logH, sigmas: c.layerMicrons.map { $0 / um }, extent: extent)
        if stopAfter == 1 { return logH }

        // Development. Inhibitors released where a layer develops hold back the others (interimage: more accurate
        // colour) and the same layer nearby (adjacency: edges sharpen). Both act on log exposure within the range
        // where development happens.
        let developed = { (logH: CIImage) -> CIImage in
            let n = logH.applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: c.toe, y: c.toe, z: c.toe, w: 0),
                "inputMaxComponents": CIVector(x: c.shoulder, y: c.shoulder, z: c.shoulder, w: 1)])
            let near = blur(n, sigma: c.interimageReachMicrons / um, extent: extent)
            let wide = blur(n, sigma: c.adjacencyReachMicrons / um, extent: extent)
            let inter = colorMatrix(near, rows: c.interimage.map { $0.map { -$0 } })
            let edges = add(colorMatrix(n, rows: diag(c.adjacency)), onto: colorMatrix(wide, rows: diag(-c.adjacency)))
            return add(edges, onto: add(inter, onto: logH)).cropped(to: extent)
        }
        logH = developed(logH)
        let metered = unrolled.map { developed(exposed($0)) }
        if stopAfter == 2 { return logH }

        // Table S: the scanner reads the negative through narrow red, green and blue LEDs (density per channel).
        let d0 = c.scanDensity[0], dR = c.scanDensity[1] - c.scanDensity[0]
        let scannedDensity = { (logH: CIImage) -> CIImage in
            cube(clamp01(matrix(logH, scale: [1 / lhR, 1 / lhR, 1 / lhR], bias: [-lh0 / lhR, -lh0 / lhR, -lh0 / lhR])), lutS, c.scanDimension)
        }
        let readEncoded = scannedDensity(logH)
        if stopAfter == 3 { return readEncoded }
        var read = matrix(readEncoded, scale: [dR, dR, dR], bias: [d0, d0, d0])
        // Grain lives in the developed dye: zero-mean noise in the density the scanner reads (so its strength never
        // shifts brightness or colour), growing with density as fitted to real scans. Most of it is shared by the
        // three channels (each dye cloud also absorbs its neighbours' colours); the rest is each layer's own. Its
        // size follows Selwyn's law from its value at the scan's pixel size.
        var scannedGrain: (((grey: CIImage, colour: CIImage)?) -> CIImage)?
        var paperGrain: ((CIImage) -> CIImage)?
        if grain > 0.001 {
            let sigma = c.grainCloudMicrons / um
            let pad = CGFloat(max(sigma, 1) * 4)
            let area = extent.insetBy(dx: -pad, dy: -pad)
            // The generator's alpha is random too, and colour filters divide by alpha first: make it opaque before
            // anything else touches it (settingAlphaOne leaves the colour values alone).
            func noise(_ salt: UInt64) -> CIImage {
                let v = seed &* 2654435761 &+ salt &* 40503
                return CIFilter.randomGenerator().outputImage!
                    .transformed(by: CGAffineTransform(translationX: -CGFloat(v % 4093), y: -CGFloat((v / 4093) % 4093)))
                    .cropped(to: area).settingAlphaOne(in: area)
            }
            // Near-Gaussian unit noise from sums of uniform samples: each channel's own from two samples
            // (std √(2/12)), the shared one from a sample's three channels (std ½), copied to all three.
            let shaped: CIImage
            let sd: Double
            if let real = realGrain(um: um, seed: seed, area: area, context: context) {
                // Real grain as the lab scanner delivered it (its blur and sharpening included): added after this
                // scanner's optics below, at the strength the fitted model gives there.
                shaped = uneven(real, um: um, noise: noise(5), extent: area)
                sd = c.grainRMS * grain * c.scanPixelMicrons / um * scanGain(um) * (c.grainTextureGain ?? 1)
            } else {
                let s6 = Double(6).squareRoot()
                let own = matrix(add(noise(1), onto: noise(2)), scale: [s6, s6, s6], bias: [-s6, -s6, -s6])
                let shared = colorMatrix(noise(3), rows: [[2, 2, 2], [2, 2, 2], [2, 2, 2]])
                let shared0 = matrix(shared, scale: [1, 1, 1], bias: [-3, -3, -3])
                let ws = c.grainShared.squareRoot(), wo = (1 - c.grainShared).squareRoot()
                let unit = add(colorMatrix(own, rows: diag(wo)), onto: colorMatrix(shared0, rows: diag(ws)))
                let clouds = blur(unit, sigma: sigma, extent: extent)
                let k = 1 / max(1e-3, blurredNoiseStd(sigma))                     // back to unit std per pixel
                shaped = matrix(clouds, scale: [k, k, k], bias: [0, 0, 0])
                // amplitude = sd · (D + floor)^power, from a small table over encoded density
                sd = c.grainRMS * grain * c.scanPixelMicrons / um
            }
            let (table, top) = grainTable(sd: sd)
            let ampUnit = cube(readEncoded, table, Self.grainDimension)          // amplitude / top: 0–1
            let amp = matrix(ampUnit, scale: top, bias: [0, 0, 0])
            if stopAfter == 7 { return shaped }
            if stopAfter == 8 { return amp }
            // noise × amplitude. Blend filters clip to 0–1, so multiply two factors that stay inside it — the
            // noise lifted and halved into 0–1 (it never reaches ±8) and the amplitude over its maximum — and undo
            // both afterwards: grain = 16·top·((n + 8)/16 · a) − 8·top·a.
            let lifted = matrix(shaped, scale: [1.0 / 16, 1.0 / 16, 1.0 / 16], bias: [0.5, 0.5, 0.5])
            func grainImage(_ lifted: CIImage, _ weight: CIImage?, peak: Double = 1) -> CIImage {
                var a = ampUnit
                if let weight { a = ampUnit.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: weight]) }
                let product = lifted.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: a])
                return add(matrix(a, scale: top.map { -8 * peak * $0 }, bias: [0, 0, 0]),
                           onto: matrix(product, scale: top.map { 16 * peak * $0 }, bias: [0, 0, 0]))
            }
            if stopAfter == 9 { return grainImage(lifted, nil) }
            if grainTexture != nil, c.grainTextureMicrons != nil {
                // Split into the grain all three channels share (its luminance) and its colour (what's left), so each can
                // follow the print's tone: the print squeezes colour out of shadows and highlights, where scans keep it.
                let luma = [0.2126, 0.7152, 0.0722]
                func part(_ rows: [[Double]]) -> CIImage {
                    matrix(colorMatrix(shaped, rows: rows), scale: [1.0 / 16, 1.0 / 16, 1.0 / 16], bias: [0.5, 0.5, 0.5])
                }
                let grey = part([luma, luma, luma])
                let colour = part(Self.grainColourRows(axes: c.grainColourAxes ?? [1, 1], luma: luma))
                // The same grey grain for areas at paper white, given their weight (0-1): brighter where the
                // negative is denser, as in the rest of the print (the other way round the two cancelled where they meet).
                if let k = c.whiteGrain, k > 0 {
                    paperGrain = { w in
                        let product = grey.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: w]), a = k * sd * 2.3 * 0.92
                        return add(matrix(w, scale: [-8 * a, -8 * a, -8 * a], bias: [0, 0, 0]), onto: matrix(product, scale: [16 * a, 16 * a, 16 * a], bias: [0, 0, 0]))
                    }
                }
                scannedGrain = { weights in
                    guard let weights else { return grainImage(lifted, nil) }
                    return add(grainImage(colour, weights.colour, peak: c.grainColourPeak), onto: grainImage(grey, weights.grey, peak: c.grainTonePeak))
                }
            } else { read = add(grainImage(lifted, nil), onto: read).cropped(to: extent) }
        }
        // The lab's colour correction, measured from near-neutral areas (in density, subtracted).
        // Measured as if normally exposed: a film camera's underexposure thins the negative, and the toe squeezes each
        // layer's density differently (under a warm lamp: red least, blue most), so measuring the thin negative would
        // take out the lamp's red but not its yellow and turn the frame olive.
        var f = labCorrection ? labFiltration(metered ?? logH, context: context, shift: underexposure * log10(2)) : [0, 0, 0]
        // The light, not the frame's colours, sets the correction, as a lab printing a roll at one setting: what
        // lifts a grey card under this light to grey. Measured from the frame alone, a room full of warm wood or a
        // frame of dry grass read as a warmer light, and the same lamp printed differently shot to shot. The frame's
        // own reading may move it by labLatitude (density) at most: enough to keep the lamp look the frame-based
        // reading was tuned with (it takes out ~0.025 more green than a grey card), not a room's wall colour.
        if labCorrection, let cast = lightCast, cast.count == 3, cast.allSatisfy({ $0.isFinite && $0 > 0.1 && $0 < 10 }) {
            let grey = greyFiltration(cast)
            let room = c.labLatitude ?? 0.03
            f = (0..<3).map { grey[$0] + min(room, max(-room, f[$0] - grey[$0])) }
        }
        // A lab printer keeps part of a warm lamp's glow (it's the mood of the picture): taking all of its red-vs-blue
        // out leaves the lamp's yellow and reads olive, worse the thinner the negative.
        if let k = c.labKeepWarm, k > 0, f[0] > f[2] {
            let t = k * (f[0] - f[2]) / 2
            f = [f[0] - t, f[1], f[2] + t]
        }
        // Variation along the roll: the lab's correction lands a little warmer, cooler, greener or more magenta. It drifts with the
        // time of the frame (`seed`), so frames of one scene match, as they do in a lab, and a re-develop does too.
        if labCorrection, let v = c.rollVariation, v.count == 2 {
            let roll = Self.rollDrift(seed), swing = v[0] * roll.warm, drift = v[1] * roll.tint
            // Lopsided, as a lab lets it go: magenta only a third as far as green, and cool half as far as warm.
            // Together they read lavender on a grey overcast sky, a cast the operator corrects first; a slightly
            // green or warm frame passes (and is what Gold rolls drift to).
            let tint = drift > 0 ? drift / 3 : drift
            let warm = swing < 0 ? swing / 2 : swing
            f = [f[0] + warm - tint / 2, f[1] + tint, f[2] - warm - tint / 2]
        }
        read = matrix(read, scale: [1, 1, 1], bias: f.map { -$0 })
        // Scanner optics, then its unsharp mask (which is what makes scanned grain crisp).
        read = blur(read, sigma: c.scannerMicrons / um, extent: extent)
        if c.sharpen > 0 {
            let soft = blur(read, sigma: c.scanPixelMicrons / um, extent: extent)
            let s = c.sharpen
            read = add(colorMatrix(soft, rows: diag(-s)), onto: matrix(read, scale: [1 + s, 1 + s, 1 + s], bias: [0, 0, 0]))
        }
        // Table C: the scanner software inverts and tone-maps each channel (with its profile for this film).
        let curve = lutC[style] ?? lutC["frontier"]!
        let toEncoded = { (img: CIImage, gain: Double) -> CIImage in
            let contrast = c.styles[style]?.contrast ?? 1.15
            let bias = (0..<3).map { (log10(gain) * c.scanGamma[$0] / contrast - d0) / dR }
            return clamp01(matrix(img, scale: [1 / dR, 1 / dR, 1 / dR], bias: bias))
        }
        // An underexposed negative's dye images are thin, and its scan comes out muddier than a full one: the real
        // Gold 200 night scans hold chroma ≤ 42 where the model alone kept a lamp-lit wall at 58 two stops under.
        // Under a warm lamp the blue layer is starved even at a normal exposure, the same thinness in one layer, and
        // well-exposed lamp frames came out at chroma ~52 against ≤ 41 in real scans. The larger of the two losses,
        // so a dim lamp-lit frame isn't muddied twice.
        let thinSaturation = 1 - max((c.underSaturationLoss ?? 0) * min(2, max(0, underexposure)),
                                     (c.warmSaturationLoss ?? 0) * (1 - min(1, max(0, daylight))))
        let thin = { (img: CIImage) -> CIImage in
            // in gamma-encoded values: desaturating linear light pulls orange toward salmon-pink
            thinSaturation >= 0.999 ? img
                : clamp01(img.applyingFilter("CILinearToSRGBToneCurve")
                    .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: thinSaturation, kCIInputBrightnessKey: 0, kCIInputContrastKey: 1])
                    .applyingFilter("CISRGBToneCurveToLinear"))
        }
        // The texture grain, by how light each spot prints: real scans hold it in the mid-tones and lose it toward
        // black and white. Taken from the grain-free print, so the grain can't change its own strength.
        func grainy(_ read: CIImage, _ print: (CIImage) -> CIImage) -> CIImage {
            guard let scannedGrain else { return read }
            guard c.grainTone != nil else { return add(scannedGrain(nil), onto: read).cropped(to: extent) }
            let tone = clamp01(print(read)).applyingFilter("CILinearToSRGBToneCurve")
            // A lamp starves the blue layer, whose grain then shows; daylight scans hold about half the speckle lamp scans do.
            let light = c.grainColourLight ?? [1, 1], d = min(1, max(0, daylight)), share = (light[0] + (light[1] - light[0]) * d) * c.grainColourKept(grain)
            var grey = cube(tone, toneCube(33) { c.grainStrength(luminance: $0) / c.grainTonePeak }, 33)
            var colour = cube(tone, toneCube(33) { share * c.grainColourStrength(luminance: $0) / c.grainColourPeak }, 33)
            if plainKept < 0.999 {
                let kept = plainWeight(tone, um: um, kept: plainKept, extent: extent)
                grey = grey.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: kept])
                colour = colour.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: kept])
            }
            return add(scannedGrain((grey, colour)), onto: read).cropped(to: extent)
        }
        // Paper white holds the print flat, which wipes out the grain added before it: scans keep a trace of it in a white sky
        // or a lit wall. Fades in over L* 92-97, where the print stops carrying its own.
        func whites(_ out: CIImage, _ clean: CIImage) -> CIImage {
            guard let paperGrain else { return out }
            let weight = cube(clamp01(clean).applyingFilter("CILinearToSRGBToneCurve"), toneCube(33) { min(1, max(0, ($0 - 0.807) / 0.105)) }, 33)
            return clamp01(add(paperGrain(weight), onto: out))
        }
        // Auto level: the scanner puts the frame's brightest areas near white and its darkest near black.
        let meterRead = metered.map { matrix(scannedDensity($0), scale: [dR, dR, dR], bias: (0..<3).map { d0 - f[$0] }) } ?? read
        guard autoLevel, let levels = levels(toEncoded(meterRead, 1).cropped(to: extent), curve: curve, style: style, base: f.map { -$0 },
                                                  grainSD: grain > 0.001 ? c.grainRMS * grain * c.scanPixelMicrons / um * scanGain(um)
                                                      * (grainTexture != nil ? c.grainTextureGain ?? 1 : 1) : 0,
                                                  underexposure: underexposure, daylight: daylight, context: context) else {
            let plain = { (img: CIImage) in cube(toEncoded(img, 1), curve, c.curveDimension) }
            return thin(plain(grainy(read, plain))).cropped(to: extent)
        }
        let day = min(1, max(0, daylight))
        let sunContrast = c.midContrast ?? 0, contrast = sunContrast + ((c.lampContrast ?? sunContrast) - sunContrast) * (1 - day)
        let sunShadows = c.shadowWarmth ?? 1, shadowWarmth = sunShadows + ((c.lampShadowWarmth ?? sunShadows) - sunShadows) * (1 - day)
        let lamp = 1 - day
        var tint = Tint()
        tint.vibrance = day * (c.vibrance ?? 0)
        tint.highlightWarmth = day * (c.highlightWarmth ?? 0)
        // A dense negative (the phone gave the scene more light than a film camera's meter would) sits above the film's warm toe: its
        // greys print L* 5-60 at b* -5, where the same scene exposed normally gives +3. A lab evens that out.
        let dense = min(1, max(0, -log2(max(levels.gain, 0.01)) / 1.2))
        tint.shadowCool = day * (c.dayShadowCool ?? 0) * (1 - dense)
        tint.denseWarm = day * dense * (c.denseWarm ?? 0)
        tint.skyTurn = day * (c.skyTurn ?? 0)
        tint.castFade = lamp * (c.castFade ?? 0)
        tint.lampWhites = lamp * (c.lampWhites ?? 0)
        tint.lampRed = lamp * (c.lampRed ?? 0)
        tint.lampGlow = lamp * (c.lampGlow ?? 0)
        tint.orangeDensity = lamp * (c.lampOrangeDensity ?? 0)
        tint.goldTop = lamp * (c.lampGoldTop ?? 0)
        tint.umber = lamp * (c.lampUmber ?? 0)
        tint.gold = lamp * (c.lampGold ?? 0) + day * (c.dayGold ?? 0)
        tint.redDensity = c.redDensity ?? 0
        tint.greenTurn = c.greenTurn ?? 0
        tint.pineTurn = day * (c.pineTurn ?? 0)
        tint.greyGreen = day * (c.greyGreen ?? 0)
        tint.skyPale = day * (c.skyPale ?? 0)
        tint.skyWeakTurn = day * (c.skyWeakTurn ?? 0)
        tint.greenCalm = c.greenCalm ?? 0
        tint.leafTurn = c.leafTurn ?? 0
        tint.skinTurn = day * (c.skinTurn ?? 0)
        tint.skinCalm = day * (c.skinCalm ?? 0)
        // Bright areas: a print whose brightest parts stop at a dull grey is brought up toward the scans' level (L* 98th
        // percentile ~94 in daylight, ~89 indoors, never under 80 in 20 scans); under a lamp the target is lower.
        let under = c.lampHighlight ?? [(c.highlightTarget ?? 92) - 6, c.highlightRaise ?? 0]
        let target = under[0] + ((c.highlightTarget ?? 92) - under[0]) * day
        let raise = min(9, max(0, (under[1] + ((c.highlightRaise ?? 0) - under[1]) * day) * (target - levels.top)))
        let white = c.paperWhite ?? 100
        let lift = levels.lift > 1.01 || shadowWarmth < 1 || contrast > 0 || raise > 0.1 || white < 100 || tint.isActive
            ? Self.liftCube(levels.lift, toe: levels.toe, contrast: contrast, pivot: levels.middle, shadowWarmth: shadowWarmth,
                            top: levels.top, raise: raise, white: white, tint: tint) : nil
        let scanned = { (img: CIImage) -> CIImage in
            clamp01(matrix(cube(toEncoded(img, levels.gain), curve, c.curveDimension), scale: levels.scale, bias: levels.bias))
        }
        // A backlit frame's subject needs the lift, its sky doesn't: lifted along, the blue turned electric and the grey of the clouds
        // went pale beside their white. A lab scanner evens out such a frame by area, from a blurred copy (Frontier's Hypertone), so
        // where the surroundings are bright only part of the lift is used.
        var held: (cube: Data, mask: CIImage)?
        if let k = c.skyHold, k > 0, lift != nil, levels.lift > 1.2 {
            let part = pow(levels.lift, 1 - k)
            let tones = scanned(read).applyingFilter("CILinearToSRGBToneCurve")
            let bright = cube(tones, toneCube(33) { min(1, max(0, ($0 - 0.12) / 0.16)) }, 33)        // L* 41-60 before the lift
            let mask = clamp01(matrix(blur(bright, sigma: 700 / um, extent: extent), scale: [1.8, 1.8, 1.8], bias: [-0.6, -0.6, -0.6], opaque: true))
            held = (Self.liftCube(part, toe: levels.toe, contrast: contrast, pivot: levels.middle, shadowWarmth: shadowWarmth,
                                  top: levels.top, raise: raise, white: white, tint: tint), mask)
        }
        let print = { (img: CIImage) -> CIImage in
            let printed = scanned(img)
            guard let lift else { return printed }
            let tones = printed.applyingFilter("CILinearToSRGBToneCurve")
            var out = cube(tones, lift, 33)
            if let held {
                out = cube(tones, held.cube, 33).applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: held.mask])
            }
            return out.applyingFilter("CISRGBToneCurveToLinear")
        }
        let clean = print(read)
        var out = print(grainy(read, print))
        // Twigs and roof edges against a white sky: the phone clipped the sky to plain white, but where a twig covers part of a pixel
        // the sky's own blue shows, and prints as a blue outline. In 223 daylight scans 1-3% of the pale tones beside a white sky are
        // bluer than it (15-20% here); the rest are warmer. Weak blues lose their tint there; a real blue sky is far stronger in colour.
        if let k = c.skyFringe, k * day > 0.01 {
            let tones = clamp01(clean).applyingFilter("CILinearToSRGBToneCurve")
            let sky = cube(tones, toneCube(33) { min(1, max(0, ($0 - 0.72) / 0.08)) }, 33)
            // and only where there is fine detail, so pale blue in the open sky stays
            let light = cube(tones, toneCube(33) { $0 }, 33)
            let detail = blur(light, sigma: 60 / um, extent: extent).applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: light])
            let edge = clamp01(matrix(blur(detail, sigma: 200 / um, extent: extent), scale: [30, 30, 30], bias: [-0.5, -0.5, -0.5]))
            // and only where the open sky around is white, not blue
            let open = clamp01(matrix(edge, scale: [-2, -2, -2], bias: [1, 1, 1]))
            let blue = cube(tones, Self.blueSkyCube(33), 33).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: open])
            let white = add(matrix(blue, scale: [-2, -2, -2], bias: [0, 0, 0]), onto: sky).cropped(to: extent)
            let near = clamp01(matrix(blur(white, sigma: (c.fringeReach ?? 1200) / um, extent: extent), scale: [9, 9, 9], bias: [-0.6, -0.6, -0.6]))
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: edge])
            // Blues go to the colour of the open sky nearby, not to one fixed cream (that ringed branches with cream against a bluish
            // sky): the sky's tint is taken out, the outline calmed, and the tint put back, so anything that isn't an outline is unchanged.
            var bare = out, tint: CIImage?
            if let match = c.skyMatch, match > 0.01 {
                let plain = sky.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: open])
                let lit = clamp01(clean).applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: plain])
                let mean = clamp01(blur(lit, sigma: 1200 / um, extent: extent)
                    .applyingFilter("CIDivideBlendMode", parameters: [kCIInputBackgroundImageKey: blur(lit, sigma: 1200 / um, extent: extent),
                                                                      kCIInputImageKey: blur(plain, sigma: 1200 / um, extent: extent)]))
                    .applyingFilter("CILinearToSRGBToneCurve")
                tint = cube(mean, Self.skyTintCube(match), 33)
                bare = matrix(out.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: cube(mean, Self.skyTintCube(match, inverse: true), 33)]),
                              scale: [2, 2, 2], bias: [0, 0, 0])
            }
            var calm = cube(clamp01(bare).applyingFilter("CILinearToSRGBToneCurve"),
                            Self.fringeCube(k * day, deepen: (c.twigDepth ?? 0) * day, to: tint == nil ? 2 : 1), 33).applyingFilter("CISRGBToneCurveToLinear")
            if let tint {
                calm = matrix(calm.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: tint]), scale: [2, 2, 2], bias: [0, 0, 0])
            }
            out = calm.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: near]).cropped(to: extent)
        }
        // Against a blue sky: a branch a little darker than the sky keeps a tenth to a third of the sky's blue in the scans, a quarter to
        // two thirds here. Only things darker than the blue right beside them, so the sky itself is never touched.
        if let share = c.twigBlue, share * day > 0.01 {
            let tones = clamp01(clean).applyingFilter("CILinearToSRGBToneCurve")
            let light = cube(tones, toneCube(33) { $0 }, 33), sky = cube(tones, Self.skyBesideCube(), 33)
            let top = light.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: sky]).cropped(to: extent)
                .clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: max(1, 120 / um)]).cropped(to: extent)
            let darker = clamp01(add(matrix(light, scale: [-1, -1, -1], bias: [0, 0, 0], opaque: true), onto: top))
            let mask = clamp01(matrix(blur(darker, sigma: 6 / um, extent: extent), scale: [12, 12, 12], bias: [-0.5, -0.5, -0.5], opaque: true))
            // and only fine detail: the soft edge of a cloud is pale blue as well, and the deeper sky beside it got a grey rim
            let fine = blur(light, sigma: 16 / um, extent: extent).applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: light])
            let twigs = clamp01(matrix(blur(fine, sigma: 100 / um, extent: extent), scale: [60, 60, 60], bias: [-0.6, -0.6, -0.6], opaque: true))
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: mask]).cropped(to: extent)
            let less = cube(clamp01(out).applyingFilter("CILinearToSRGBToneCurve"), Self.twigBlueCube(share * day), 33).applyingFilter("CISRGBToneCurveToLinear")
            out = less.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: twigs]).cropped(to: extent)
        }
        // Clouds in a pale sky: the print curve flattens them (local spread L* 0.6, against 0.9 in 111 scans of white skies). Their
        // light and dark is brought back, compared only with other pale areas, so a dark tree leaves no glow around it.
        if let k = c.skyTone, k * day > 0.01 {
            let tones = clamp01(clean).applyingFilter("CILinearToSRGBToneCurve")
            let light = cube(tones, toneCube(33) { $0 }, 33)
            // open sky only: fine twigs against it are pale too, and taken for cloud they sank into a grey fog
            let detail = blur(light, sigma: 60 / um, extent: extent).applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: light])
            let open = clamp01(matrix(blur(detail, sigma: 200 / um, extent: extent), scale: [-60, -60, -60], bias: [1.6, 1.6, 1.6]))
            let pale = cube(tones, toneCube(33) { min(1, max(0, ($0 - 0.5) / 0.15)) }, 33)
                .applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: open]).cropped(to: extent)
            let held = light.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: extent), kCIInputMaskImageKey: pale])
            let near = matrix(blur(held, sigma: 200 / um, extent: extent), scale: [k * day, k * day, k * day], bias: [0, 0, 0], opaque: true)
            let wide = matrix(blur(held, sigma: 1500 / um, extent: extent), scale: [-k * day, -k * day, -k * day], bias: [0, 0, 0], opaque: true)
            // Broken cloud against blue has all the contrast it needs: added to in full, its whites burnt out and its edges went hard.
            var change = add(near, onto: wide)
            if let most = c.skyToneMost {
                change = matrix(matrix(change, scale: [1, 1, 1], bias: [0.5, 0.5, 0.5]).applyingFilter("CIColorClamp", parameters: [
                    "inputMinComponents": CIVector(x: 0.5 - most, y: 0.5 - most, z: 0.5 - most, w: 0),
                    "inputMaxComponents": CIVector(x: 0.5 + most, y: 0.5 + most, z: 0.5 + most, w: 1)]), scale: [1, 1, 1], bias: [-0.5, -0.5, -0.5])
            }
            let toned = clamp01(add(change, onto: out))
            out = toned.applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: out, kCIInputMaskImageKey: pale]).cropped(to: extent)
        }
        return thin(whites(out, clean)).cropped(to: extent)
    }

    static let grainDimension = 33

    /// A small copy for measuring, each pixel the average of the area it covers. A plain scale transform only does
    /// that on the Mac: on iPhone Core Image samples single pixels when shrinking, so stray dark specks read as the
    /// frame's black, the auto-level pulled too little and the blacks came out lifted (and the measures were noisy).
    private func averaged(_ img: CIImage, scale k: CGFloat) -> CIImage {
        guard k < 0.5 else { return img.transformed(by: CGAffineTransform(scaleX: k, y: k)) }
        return img.clampedToExtent().applyingGaussianBlur(sigma: 0.5 / k).cropped(to: img.extent)
            .transformed(by: CGAffineTransform(scaleX: k, y: k))
    }

    /// How far the scan may darken a frame whose highlights already pass white: like a lab scanner reading a dense
    /// negative, it pulls a lamp-lit or sunny frame down up to a stop rather than burning its highlights flat.
    nonisolated(unsafe) static var minScanGain: Double = 0.5

    /// Process Zero frames (the sensor's raw data, decoded without Apple's processing) carry a coloured black
    /// offset: some of the sensor's black level is left in, then multiplied by the lens-shading correction (which
    /// grows toward the corners) and a warm white balance's big blue gain. It reads as purple shadows, strongest at
    /// the edges, and film's shadow lift shows it plainly; film itself has no such floor. Measure it where the
    /// frame is truly dark, on a coarse grid (cells without deep shadow take a radial fit of the rest), and take
    /// it out as the additive offset it is. Its grey part stays: only the colour excess over neutral is removed.
    func neutralBlackFloor(_ scene: CIImage, context: CIContext) -> CIImage {
        let e = scene.extent
        guard e.width > 64, e.height > 64 else { return scene }
        let w = 256, h = max(32, Int((256 * e.height / e.width).rounded()))
        let small = scene.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY))
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: CGFloat(w) / e.width,
                                                                    kCIInputAspectRatioKey: (CGFloat(h) / e.height) / (CGFloat(w) / e.width)])
        guard let px = Self.readBack(small, CGRect(x: 0, y: 0, width: w, height: h), context: context) else { return scene }
        let luma = [0.2126, 0.7152, 0.0722]
        let gx = 8, gy = 6
        var cells: [(r2: Double, offset: [Double])] = []
        var fadeEnds: [Double] = []
        var grid = [[Double]?](repeating: nil, count: gx * gy)
        func radius2(_ cx: Double, _ cy: Double) -> Double {           // 0 at the centre, 1 in the corners
            let dx = (cx - 0.5) * 2, dy = (cy - 0.5) * 2; return (dx * dx + dy * dy) / 2
        }
        for cy in 0..<gy {
            for cx in 0..<gx {
                var pts: [(y: Double, rgb: [Double])] = []
                for j in (cy * h / gy)..<((cy + 1) * h / gy) {
                    for i in (cx * w / gx)..<((cx + 1) * w / gx) {
                        let k = (j * w + i) * 4
                        let rgb = (0..<3).map { Double(px[k + $0]) }
                        guard rgb.allSatisfy(\.isFinite) else { continue }
                        pts.append(((0..<3).reduce(0) { $0 + luma[$1] * rgb[$1] }, rgb))
                    }
                }
                guard pts.count > 20 else { continue }
                pts.sort { $0.y < $1.y }
                let n = max(5, pts.count / 10)
                let mean = (0..<3).map { k in pts.prefix(n).reduce(0) { $0 + $1.rgb[k] } / Double(n) }
                let y = (0..<3).reduce(0) { $0 + luma[$1] * mean[$1] }
                guard y < 0.03 else { continue }                       // no deep shadow here: can't tell
                let off = mean.map { $0 - y }
                grid[cy * gx + cx] = off
                fadeEnds.append(y + 5 * off.map(abs).max()!)
                cells.append((radius2((Double(cx) + 0.5) / Double(gx), (Double(cy) + 0.5) / Double(gy)), off))
            }
        }
        guard cells.count >= 3 else { return scene }
        // radial fit offset = a + b·r² per channel (least squares), for the cells with no deep shadow
        let fit: [(Double, Double)] = (0..<3).map { k in
            let n = Double(cells.count)
            let sx = cells.reduce(0) { $0 + $1.r2 }, sy = cells.reduce(0) { $0 + $1.offset[k] }
            let sxx = cells.reduce(0) { $0 + $1.r2 * $1.r2 }, sxy = cells.reduce(0) { $0 + $1.r2 * $1.offset[k] }
            let d = n * sxx - sx * sx
            guard abs(d) > 1e-9 else { return (sy / n, 0) }
            let b = (n * sxy - sx * sy) / d
            return ((sy - b * sx) / n, b)
        }
        var map = [Float](repeating: 0, count: gx * gy * 4)
        for cy in 0..<gy {
            for cx in 0..<gx {
                let r2 = radius2((Double(cx) + 0.5) / Double(gx), (Double(cy) + 0.5) / Double(gy))
                let off = grid[cy * gx + cx] ?? fit.map { $0.0 + $0.1 * r2 }
                // CIImage rows run bottom-up
                let k = ((gy - 1 - cy) * gx + cx) * 4
                for c in 0..<3 { map[k + c] = Float(-min(0.2, max(-0.2, off[c]))) }
                map[k + 3] = 1
            }
        }
        let data = map.withUnsafeBufferPointer { Data(buffer: $0) }
        let field = CIImage(bitmapData: data, bytesPerRow: gx * 16, size: CGSize(width: gx, height: gy), format: .RGBAf, colorSpace: nil)
            .clampedToExtent()
            .transformed(by: CGAffineTransform(scaleX: e.width / CGFloat(gx), y: e.height / CGFloat(gy)))
            .transformed(by: CGAffineTransform(translationX: e.minX, y: e.minY))
        let smooth = blur(field.cropped(to: e.insetBy(dx: -e.width / 4, dy: -e.height / 4)), sigma: Double(e.width) / Double(gx) * 0.6, extent: e)
        // The bias only exists where the signal is within the noise of zero (clipping a noisy value lifts its mean
        // by up to 0.4σ, nothing by 2σ above): fade the correction out by then, so lit areas keep their colour.
        fadeEnds.sort()
        let fadeEnd = min(0.06, max(0.004, fadeEnds[fadeEnds.count / 2]))
        let luma3 = luma.map { -$0 / fadeEnd }
        let weight = matrix(colorMatrix(scene, rows: [luma3, luma3, luma3]), scale: [1, 1, 1], bias: [1, 1, 1])
            .applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1),
                                                         "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
        // offset × weight with a 0–1 blend: lift the offset (|o| ≤ 0.15) into 0–1, multiply, take the lift back out.
        let lifted = matrix(smooth, scale: [2, 2, 2], bias: [0.5, 0.5, 0.5])
        let product = lifted.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: weight])
        let correction = add(matrix(weight, scale: [-0.25, -0.25, -0.25], bias: [0, 0, 0]),
                             onto: matrix(product, scale: [0.5, 0.5, 0.5], bias: [0, 0, 0]))
        let evened = add(correction, onto: scene)
        // Below that, single pixels are still off: where one channel was cut at zero the others' noise survives, and
        // no average undoes that. Colour that deep is noise anyway (film's own deepest shadows are the lab's
        // neutral black), so pull it to grey, the same weight: fully at the floor, none by the fade's end.
        let grey = colorMatrix(evened, rows: [luma, luma, luma])
        let chroma = add(colorMatrix(grey, rows: diag(-1)), onto: evened)        // signed, small this deep
        let liftedChroma = matrix(chroma, scale: [1, 1, 1], bias: [0.5, 0.5, 0.5])
        let weighted = liftedChroma.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: weight])
        let removed = add(matrix(weight, scale: [-0.5, -0.5, -0.5], bias: [0, 0, 0]), onto: weighted)  // chroma × weight
        return add(matrix(removed, scale: [-1, -1, -1], bias: [0, 0, 0]), onto: evened)
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 1), "inputMaxComponents": CIVector(x: 1e4, y: 1e4, z: 1e4, w: 1)])
            .cropped(to: e)
    }

    /// The real-grain texture over `area` at `um` microns per pixel, as unit-std noise per channel. Two tilings (one turned
    /// 30°) are summed into a swatch, and the area is quilted from random pieces of it: tiled straight across the photo, the
    /// same grain came back every 610 pixels and strong grain showed it as a pattern. Seeded: a re-develop gets the same grain.
    private func realGrain(um: Double, seed: UInt64, area: CGRect, context: CIContext) -> CIImage? {
        guard let tex = grainTexture, let texUM = c.grainTextureMicrons else { return nil }
        let scale = texUM / um
        let decoded = matrix(tex, scale: [255.0 / 32, 255.0 / 32, 255.0 / 32], bias: [-4, -4, -4])
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = decoded; lanczos.scale = Float(scale); lanczos.aspectRatio = 1
        guard let small = lanczos.outputImage else { return nil }
        let side = small.extent.width
        let n = min(1280, max(256, Int((2 * side).rounded()))), swatch = CGRect(x: 0, y: 0, width: n, height: n)
        func layer(_ angle: Double, _ salt: UInt64) -> CIImage {
            let v = seed &* 2654435761 &+ salt &* 40503
            let shift = CGAffineTransform(translationX: -CGFloat(v % 997) / 997 * side, y: -CGFloat((v / 997) % 991) / 991 * side)
            let tile = CIFilter.affineTile()
            tile.inputImage = small.cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
            tile.transform = CGAffineTransform(rotationAngle: angle)
            return tile.outputImage!.transformed(by: shift).cropped(to: swatch)
        }
        let field = add(layer(0, 11), onto: layer(.pi / 6, 12))
        // Measure what the two tilings and the resampling left (mean and std per channel), and undo it. In Float: squared on
        // the GPU, the faint grain of a small picture was lost to half-float rounding and came out many times too strong.
        guard let px = Self.readBack(field, swatch, context: context) else { return nil }
        var m = [0.0, 0, 0], sq = [0.0, 0, 0]
        for i in 0..<(n * n) { for k in 0..<3 { let v = Double(px[i * 4 + k]); m[k] += v; sq[k] += v * v } }
        m = m.map { $0 / Double(n * n) }
        let sd = (0..<3).map { max(1e-3, max(0, sq[$0] / Double(n * n) - m[$0] * m[$0]).squareRoot()) }
        guard m.allSatisfy(\.isFinite), sd.allSatisfy(\.isFinite) else { return nil }
        let mean = SIMD4<Float>(Float(m[0]), Float(m[1]), Float(m[2]), 0), k = SIMD4<Float>(Float(1 / sd[0]), Float(1 / sd[1]), Float(1 / sd[2]), 0)
        let unit = (0..<(n * n)).map { (SIMD4<Float>(px[$0 * 4], px[$0 * 4 + 1], px[$0 * 4 + 2], 0) - mean) * k }
        let whole = area.integral, w = Int(whole.width), h = Int(whole.height)
        guard w > 0, h > 0 else { return nil }
        // stored 8-bit as 128 + 32·g, like the texture itself
        let image = CIImage(bitmapData: Self.quilt(unit, side: n, width: w, height: h, seed: seed), bytesPerRow: w * 4,
                            size: CGSize(width: w, height: h), format: .RGBA8, colorSpace: nil)
        return matrix(image, scale: [255.0 / 32, 255.0 / 32, 255.0 / 32], bias: [-4, -4, -4])
            .transformed(by: CGAffineTransform(translationX: whole.minX, y: whole.minY)).cropped(to: area)
    }

    /// Covers width × height with overlapping square pieces of `swatch` (side × side, zero mean, unit std), each from a random
    /// place and flipped at random, encoded 128 + 32·g in RGBA8. Overlaps fade as sine and cosine, whose squares add to 1, so
    /// the grain is as strong across a join as inside a piece.
    static func quilt(_ swatch: [SIMD4<Float>], side n: Int, width: Int, height: Int, seed: UInt64) -> Data {
        let piece = min(256, n * 2 / 5), overlap = piece / 4, step = piece - overlap
        let across = width / step + 2
        let ramp = (0..<piece).map { i -> Float in
            let edge = min(i, piece - 1 - i)
            return edge >= overlap ? 1 : sin(Float.pi / 2 * (Float(edge) + 0.5) / Float(overlap))
        }
        func pick(_ column: Int, _ row: Int) -> (x: Int, y: Int, flipX: Bool, flipY: Bool) {      // SplitMix64
            var z = seed &+ UInt64(row * across + column + 1) &* 0x9E3779B97F4A7C15
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; z ^= z >> 31
            let room = UInt64(n - piece + 1)
            return (Int((z & 0xFFFFFF) % room), Int(((z >> 24) & 0xFFFFFF) % room), z >> 62 & 1 == 1, z >> 63 == 1)
        }
        var data = Data(count: width * height * 4)
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: SIMD4<UInt8>.self)
            swatch.withUnsafeBufferPointer { src in
                ramp.withUnsafeBufferPointer { ramp in
                    let bands = 16
                    DispatchQueue.concurrentPerform(iterations: bands) { band in
                        var line = [SIMD4<Float>](repeating: .zero, count: width)
                        for y in (height * band / bands)..<(height * (band + 1) / bands) {
                            for x in 0..<width { line[x] = .zero }
                            // the grid starts one overlap outside, so every pixel is covered in full
                            let gy = y + overlap
                            for row in max(0, (gy - piece) / step)...(gy / step) {
                                let iy = gy - row * step
                                guard iy < piece else { continue }
                                for column in 0..<across {
                                    let x0 = column * step - overlap, from = max(0, x0), to = min(width, x0 + piece)
                                    guard from < to else { continue }
                                    let p = pick(column, row), base = (p.y + (p.flipY ? piece - 1 - iy : iy)) * n + p.x, fade = ramp[iy]
                                    for x in from..<to {
                                        let ix = x - x0
                                        line[x] += src[base + (p.flipX ? piece - 1 - ix : ix)] * (fade * ramp[ix])
                                    }
                                }
                            }
                            for x in 0..<width {
                                let v = (line[x] * 32 + 128.5).clamped(lowerBound: .zero, upperBound: SIMD4(repeating: 255))
                                out[y * width + x] = SIMD4(UInt8(v.x), UInt8(v.y), UInt8(v.z), 255)
                            }
                        }
                    }
                }
            }
        }
        return data
    }

    /// The colour part of the grain (what its luminance leaves), stronger or weaker along green-magenta and red-blue. In scans
    /// colour speckle runs mostly from green-yellow to magenta-blue, not every way alike.
    static func grainColourRows(axes: [Double], luma: [Double]) -> [[Double]] {
        let p = axes[0], q = axes[1], out = [[-1.0 / 3, 0.5], [2.0 / 3, 0], [-1.0 / 3, -0.5]]    // per unit of g − (r + b)/2 and of r − b
        let mixed = out.map { [1.0 / 3 - p * $0[0] / 2 + q * $0[1], 1.0 / 3 + p * $0[0], 1.0 / 3 - p * $0[0] / 2 - q * $0[1]] }
        let grey = (0..<3).map { i in (0..<3).reduce(0) { $0 + luma[$1] * mixed[$1][i] } }
        return mixed.map { row in (0..<3).map { row[$0] - grey[$0] } }
    }

    /// Real grain is patchy: its strength wanders by a quarter or so from place to place. Multiplies the noise by a slow
    /// random field around 1, so its average (and the picture's colour and brightness) stays put.
    private func uneven(_ grain: CIImage, um: Double, noise: CIImage, extent: CGRect) -> CIImage {
        guard let u = c.grainUneven, u.count == 2, u[0] > 0, u[1] / um > 1 else { return grain }
        // drawn small and scaled up: blurring full-size noise this wide would leave almost nothing to amplify
        let cell = u[1] / um, small = CGRect(x: 0, y: 0, width: (extent.width / cell).rounded(.up) + 8, height: (extent.height / cell).rounded(.up) + 8)
        let origin = noise.extent.origin
        let field = noise.transformed(by: CGAffineTransform(translationX: -origin.x.rounded(.up), y: -origin.y.rounded(.up)))
            .cropped(to: small).clampedToExtent()
            .applyingFilter("CIBicubicScaleTransform", parameters: [kCIInputScaleKey: cell])
            .transformed(by: CGAffineTransform(translationX: extent.minX - 3 * cell, y: extent.minY - 3 * cell)).cropped(to: extent)
        // a sample's three channels summed: mean 1.5, std ½, so the weight's std is u[0] (less what the scaling smooths).
        // w = weight / 2, inside 0-1.
        let k = u[0], w = clamp01(colorMatrix(field, rows: Array(repeating: [k, k, k], count: 3))
            .applyingFilter("CIColorMatrix", parameters: ["inputBiasVector": CIVector(x: 0.5 - 1.5 * k, y: 0.5 - 1.5 * k, z: 0.5 - 1.5 * k, w: 0)]))
        let lifted = matrix(grain, scale: [1.0 / 16, 1.0 / 16, 1.0 / 16], bias: [0.5, 0.5, 0.5])
        let product = lifted.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: w])
        return add(matrix(w, scale: [-16, -16, -16], bias: [0, 0, 0]), onto: matrix(product, scale: [32, 32, 32], bias: [0, 0, 0])).cropped(to: extent)
    }

    /// `kept` in the plain, mid-dark areas of a grain-free print (encoded), 1 where there is texture, in the lights and in deep shadow.
    func plainWeight(_ tone: CIImage, um: Double, kept: Double, extent: CGRect) -> CIImage {
        let y = colorMatrix(tone, rows: Array(repeating: [0.2126, 0.7152, 0.0722], count: 3))
        let fine = blur(y, sigma: 6 / um, extent: extent)               // under the camera's own noise
        let texture = fine.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: blur(y, sigma: 60 / um, extent: extent)])
        // A plain wall holds 0.005-0.009 of texture, concrete 0.012-0.014.
        let plain = clamp01(matrix(blur(texture, sigma: 250 / um, extent: extent), scale: [-125, -125, -125], bias: [1.625, 1.625, 1.625], opaque: true))
        let middle = cube(tone, toneCube(33) { y in                      // L* 18-28 up to 58-68
            let l = 116 * (y > 0.008856 ? cbrt(y) : 7.787 * y + 16.0 / 116) - 16
            return min(1, max(0, (l - 18) / 10)) * min(1, max(0, (68 - l) / 10))
        }, 33)
        let mask = plain.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: middle])
        let k = kept - 1
        return matrix(mask, scale: [k, k, k], bias: [1, 1, 1], opaque: true).cropped(to: extent)
    }

    /// How much the scanner's blur and sharpening scale the grain at this pixel size (baked from the model).
    private func scanGain(_ um: Double) -> Double {
        let t = c.grainScanGain
        guard let first = t.first, let last = t.last else { return 1 }
        if um <= first[0] { return first[1] }
        if um >= last[0] { return last[1] }
        for i in 1..<t.count where um <= t[i][0] {
            let f = (um - t[i - 1][0]) / (t[i][0] - t[i - 1][0]); return t[i - 1][1] * (1 - f) + t[i][1] * f
        }
        return 1
    }

    /// Grain amplitude (density std) as a colour cube over encoded scanner density, normalised to 0–1, and the scale
    /// that undoes the normalisation.
    private func grainTable(sd: Double) -> (Data, [Double]) {
        let N = Self.grainDimension
        let d0 = c.scanDensity[0], dR = c.scanDensity[1] - c.scanDensity[0]
        func f(_ t: Double) -> Double {             // fades out toward the bare film base, where there is no dye
            let d = max(d0 + t * dR, 0)
            return sd * pow(d + c.grainFloor, c.grainPower) * d / (d + c.grainFade)
        }
        let values = (0..<N).map { f(Double($0) / Double(N - 1)) }
        let top = max(values.max() ?? 1, 1e-9)
        let ramp = values.map { Float($0 / top) }
        var v = [Float](repeating: 1, count: N * N * N * 4)
        for bi in 0..<N { for gi in 0..<N { for ri in 0..<N {
            let o = ((bi * N + gi) * N + ri) * 4
            v[o] = ramp[ri]; v[o + 1] = ramp[gi]; v[o + 2] = ramp[bi]
        } } }
        return (v.withUnsafeBufferPointer { Data(buffer: $0) }, [top, top, top])
    }

    /// A 0–1 weight by luminance, as a colour cube over the sRGB-encoded print.
    private func toneCube(_ n: Int, _ weight: (Double) -> Double) -> Data {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let l = (0..<n).map { lin(Double($0) / Double(n - 1)) }
        var v = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let w = Float(weight(0.2126 * l[r] + 0.7152 * l[g] + 0.0722 * l[b]))
            let o = ((b * n + g) * n + r) * 4
            v[o] = w; v[o + 1] = w; v[o + 2] = w
        } } }
        return v.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// The scanner's auto level, from a small copy of the encoded scanner reading (one GPU readback; the scan
    /// table is then applied on the CPU). White: the brightest 1% goes to ~97%, solved through the highlight
    /// shoulder, brightening up to 4×, never darkening. The white gain is a shift in density ahead of the scan table,
    /// which also moves each channel's film-base black by a different amount (a purple cast in black areas), so each
    /// channel's base is put back where it sits at gain 1, as a scanner sets black from the film base. Black: then
    /// the darkest 0.5% goes to near black (never lifting). Returns the gain and the per-channel matrix to apply.
    private func levels(_ encoded: CIImage, curve: Data, style: String, base baseDensity: [Double], grainSD: Double,
                        underexposure: Double, daylight: Double, context: CIContext)
        -> (gain: Double, scale: [Double], bias: [Double], lift: Double, toe: Double, middle: Double, top: Double)? {
        let e = encoded.extent
        let k = min(1, 360 / max(e.width, e.height))
        let small = averaged(encoded, scale: k)
        let r = small.extent.integral, w = Int(r.width), h = Int(r.height)
        guard w > 4, h > 4 else { return nil }
        guard let px = Self.readBack(small, r, context: context) else { return nil }
        var samples: [[Double]] = []
        samples.reserveCapacity(w * h)
        var central: [Int] = []                                    // the samples in the middle of the frame (60% each way)
        for i in 0..<(w * h) {
            let v = [Double(px[i * 4]), Double(px[i * 4 + 1]), Double(px[i * 4 + 2])]
            if v.allSatisfy(\.isFinite) {
                if abs(Double(i % w) / Double(w) - 0.5) < 0.3, abs(Double(i / w) / Double(h) - 0.5) < 0.3 { central.append(samples.count) }
                samples.append(v)
            }
        }
        guard samples.count > 20 else { return nil }
        let contrast = c.styles[style]?.contrast ?? 1.15
        let W = c.styles[style]?.white ?? 4
        let dR = c.scanDensity[1] - c.scanDensity[0]
        let table = curve.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        func shift(_ gain: Double) -> [Double] { (0..<3).map { log10(gain) * c.scanGamma[$0] / contrast / dR } }
        func scanned(_ x: [Double], _ gain: Double) -> [Double] {
            let sh = shift(gain)
            return sampleCube(table, c.curveDimension, (0..<3).map { min(1, max(0, x[$0] + sh[$0])) })
        }
        // The small copy has the grain averaged out, but the scan shows it, and through the curve's shoulder and
        // black clip grain shifts the average: evaluate each sample at ± its local grain (exact to second order for
        // Gaussian noise; mostly shared by the channels, so one sign for all three).
        func seen(_ x: [Double], _ gain: Double) -> [Double] {
            guard grainSD > 0 else { return scanned(x, gain) }
            let o = scanned(x, gain)
            let tone = grainTexture == nil ? 1 : c.grainStrength(luminance: 0.2126 * o[0] + 0.7152 * o[1] + 0.0722 * o[2])
            let sigma = (0..<3).map { k -> Double in
                let d = max(c.scanDensity[0] + x[k] * dR, 0)
                return tone * grainSD * pow(d + c.grainFloor, c.grainPower) * d / (d + c.grainFade) / dR
            }
            let up = scanned((0..<3).map { x[$0] + sigma[$0] }, gain), down = scanned((0..<3).map { x[$0] - sigma[$0] }, gain)
            return (0..<3).map { 0.5 * (up[$0] + down[$0]) }
        }
        func luminance(_ gain: Double, grain: Bool = true) -> [Double] {
            samples.map { s in
                let o = grain ? seen(s, gain) : scanned(s, gain); return 0.2126 * o[0] + 0.7152 * o[1] + 0.0722 * o[2]
            }
        }
        func percentile(_ y: [Double], _ p: Double) -> Double {
            let s = y.sorted(); return s[min(s.count - 1, max(0, Int(Double(s.count) * p / 100)))]
        }
        func inverse(_ y: Double) -> Double {                       // x where the shoulder gives y
            let y = min(max(y, 1e-4), 0.999), a = 1 / (W * W), b = 1 - y
            return (-b + (b * b + 4 * a * y).squareRoot()) / (2 * a)
        }
        // Solve without grain first (up to 4×), then let the gain make up only what grain takes away, so heavy grain
        // never darkens the scan on average.
        func solve(_ start: Double, cap: Double, grain: Bool) -> (Double, [Double]) {
            var gain = start, y = luminance(gain, grain: grain)
            for _ in 0..<3 {
                let hi = percentile(y, c.whitePercentile)
                if abs(hi - c.whiteTarget) <= c.whiteTarget * 0.005 || (hi > c.whiteTarget && gain <= Self.minScanGain) { break }
                gain = min(cap, max(Self.minScanGain, gain * inverse(c.whiteTarget) / inverse(hi)))
                y = luminance(gain, grain: grain)
            }
            return (gain, y)
        }
        var (gain, y) = solve(1, cap: 4, grain: false)
        var grainExtra = 1.0
        if grainSD > 0 {
            let clean = percentile(y, c.whitePercentile)
            let grainy = percentile(luminance(gain, grain: true), c.whitePercentile)
            let extra = min(2, max(1, inverse(clean) / inverse(max(grainy, 1e-3))))
            (gain, y) = solve(gain, cap: gain * extra, grain: true)
            grainExtra = extra
        }
        // A lab prints a roll at one setting: the frame's exposure decides how bright it prints, not what's in it.
        // Left to the white point alone, a frame with the sun or a lamp in it printed up to 1.6 stops darker and one
        // without a highlight 2 stops brighter, though the camera had exposed them alike. The roll's gain (raised for
        // a thin negative, as the scanner does) is kept; the frame's content may move it by printLatitude at most.
        if let anchor = c.printGain {
            let steady = min(4, anchor * pow(2, min(2, max(0, underexposure)))) * grainExtra
            let room = pow(2, c.printLatitude ?? 0.33)
            gain = min(steady * room, max(steady / room, gain))
            y = luminance(gain)
        }
        // A big bright area (an overcast sky, snow, a white wall) isn't a highlight: the white point above pins it at
        // white, where it prints flat and textureless. Film keeps such a sky a pale grey with its tone in it, so
        // the brightest tenth of the frame is held at skyCap (only ever darkening, to at most 0.6 × minScanGain).
        if let cap = c.skyCap, percentile(y, 90) > cap {
            var lo = Self.minScanGain * 0.6, hi = gain                // a dense overcast sky may take a little more
            for _ in 0..<8 { let g = (lo * hi).squareRoot(); if percentile(luminance(g), 90) > cap { hi = g } else { lo = g } }
            gain = lo
        }
        // A backlit, sunny or overcast frame: the phone exposed for the sky, so the scene's middle sits low. A lab
        // prints such a negative for the subject: the median is brought up to the floor. Not with the exposure
        // (that burnt the sky to flat white) but as a lift of the mid-tones that leaves the highlights and blacks
        // where they are (`lift`, applied after the scan). Only in good daylight (fading out by half a stop under,
        // and under warm lamplight, `daylight` 0): a lamp-lit room is meant to stay moody.
        var midLift = 1.0, toe = c.liftToe ?? 0.02
        if let floor = c.midFloor, underexposure < 0.5, daylight > 0.01 {
            let weight = (1 - max(0, underexposure) / 0.5) * min(1, daylight)
            // The subject is mostly in the middle: the whole frame's median and the middle's count alike. (On the whole frame
            // alone a bright sky passed for a bright photo: the middle printed at L* 45, against 60 in real scans.)
            let clean = luminance(gain, grain: false), all = percentile(clean, 50)
            let m = central.count > 20 ? (max(1e-6, all) * max(1e-6, percentile(central.map { clean[$0] }, 50))).squareRoot() : all
            // a backlit frame's middle is itself in shadow: the fade starts below it, or the lift would miss its subject
            toe = min(toe, max(0.02, m))
            let w = Self.liftWeight(m, toe: toe)
            if m > 1e-4, m < floor, w > 0.05 { midLift = pow(min(c.midLiftMax ?? 4, pow(floor / m, 1 / w)), weight) }   // past 9.5 the curve would bend back
        }
        guard gain.isFinite else { return nil }
        // film base per channel: where it lands at this gain, and where it belongs (gain 1, made neutral)
        let baseIn = baseDensity.map { ($0 - c.scanDensity[0]) / dR }      // the film base as read, after the lab's correction
        let base = scanned(baseIn, gain), home = scanned(baseIn, 1).reduce(0, +) / 3
        // Both ways: the lab's colour balance moves each channel's base up or down, and the scanner puts every
        // channel's own base at black before the balance shows, so a warm light stays warm down into the shadows.
        // (Correcting only the channels it lifted crushed the lab-lowered red in dark tones: lamp-lit frames went
        // olive, more so the darker they were.) The neutral remainder is taken out by the auto-black below.
        let lift = base.map { min(0.2, max(-0.2, $0 - home)) }
        // v = (o − lift) / (1 − lift) per channel, then the darkest 0.5% to black: w = (v − b) / (1 − b)
        let yv = samples.map { s -> Double in
            let o = seen(s, gain)
            let v = (0..<3).map { (o[$0] - lift[$0]) / (1 - lift[$0]) }
            return 0.2126 * v[0] + 0.7152 * v[1] + 0.0722 * v[2]
        }
        let lo = percentile(yv, c.blackPercentile)
        let b = min(0.06, max(0, lo - c.blackTarget))
        guard b.isFinite, lift.allSatisfy(\.isFinite) else { return nil }
        let scale = lift.map { 1 / ((1 - $0) * (1 - b)) }
        let bias = lift.map { -($0 / (1 - $0) + b) / (1 - b) }
        // The print's middle tone (L*), which the mid-tone contrast turns around. Dim frames turn lower, so they aren't
        // darkened; bright ones no higher than 44, or their mid-tones would be.
        let m = max(0, (percentile(yv, 50) - b) / (1 - b)), y50 = m * pow(midLift, Self.liftWeight(m, toe: toe))
        let middle = min(44, max(20, 116 * (y50 > 0.008856 ? cbrt(y50) : 7.787 * y50 + 16.0 / 116) - 16))
        // and its brightest areas (L* of the 98th percentile, contrast included), which `highlight` brings up
        let t = min(1, max(0, (percentile(yv, 98) - b) / (1 - b)))
        let t1 = t * pow(midLift, Self.liftWeight(t, toe: toe)), t2 = t1 * Self.contrastGain(t1, c.midContrast ?? 0, pivot: middle)
        let top = min(100, 116 * (t2 > 0.008856 ? cbrt(t2) : 7.787 * t2 + 16.0 / 116) - 16)
        return (gain, scale, bias, midLift, toe, middle, top)
    }

    /// Highlights, L* in and out. `raise` L* is added at `top` (the frame's brightest areas), fading to none well below it and at
    /// white, so a grey sky gains tone rather than going flat. Then white rolls off to the paper's own `white`.
    static func highlightStart(_ top: Double) -> Double { min(50, max(0, top - 35)) }
    static func highlight(_ l: Double, top: Double, raise: Double, white: Double) -> Double {
        var l = l
        let from = highlightStart(top)
        if raise > 0, l > from {
            if l < top { let t = (l - from) / (top - from); l += raise * t * t * (3 - 2 * t) } else { l += raise * max(0, 100 - l) / max(1, 100 - top) }
        }
        if white < 100, l > 86 { let t = min(1, (l - 86) / 14); l -= (100 - white) * t * t }
        return l
    }

    /// How much of the mid-tone lift a scan luminance takes: all of it in the low mids, fading to none at white
    /// (highlights keep their tone) and at black (the black point stays put).
    static func liftWeight(_ y: Double, toe: Double = 0.02) -> Double {
        let t = min(1, max(0, y / toe)), fade = t * t * (3 - 2 * t)
        return fade * pow(max(0, 1 - y), 3)
    }

    /// The print's colour finish, measured against 20 real Gold 200 scans. In daylight: muted colours a little richer
    /// (strong ones as they were, so sunny frames get no louder) and pale greys cream instead of blue-grey. Under
    /// lamps: dark near-greys lose the yellow cast while coloured things keep it, so black stays black beside warm wood.
    struct Tint {
        var vibrance = 0.0, highlightWarmth = 0.0, castFade = 0.0
        var redDensity = 0.0                             // strong reds print darker, and warmer as they lighten
        var lampWhites = 0.0                             // under a lamp: pale things keep less of its orange than wood or skin
        var lampRed = 0.0                                // under a lamp: weak yellows in the darker half turn from olive to brown
        var gold = 0.0                                   // warm colours turn from orange to gold as they brighten
        var shadowCool = 0.0                             // daylight: b* taken off near-grey shadows
        var orangeDensity = 0.0                          // under a lamp: strong oranges print deeper and richer
        var goldTop = 0.0, umber = 0.0                   // under a lamp: more gold in its brightest light, and red-brown in its dimmest
        var lampGlow = 0.0                               // under a lamp: extra colour in bright warm light
        var greenTurn = 0.0, greenCalm = 0.0             // foliage: degrees toward green, and share of its strong colour removed
        var leafTurn = 0.0                               // leaves (not dry grass): further degrees toward blue-green
        var skinTurn = 0.0, skinCalm = 0.0               // daylight skin: degrees from pink toward gold, share of its colour above chroma 22 removed
        var pineTurn = 0.0                               // daylight: degrees that yellow-greens (pines, lawns) turn toward green
        var greyGreen = 0.0                              // near-greys keep this much less of a green tinge, and it isn't brought out
        var skyPale = 0.0                                // bright blues keep this much less of what they hold above the scans' strength
        var skyWeakTurn = 0.0                            // weak blues turn this many degrees further
        var skyTurn = 0.0                                // blues turn this many degrees from violet toward cyan
        var denseWarm = 0.0                              // dense negatives: b* given back to their cold near-greys
        var isActive: Bool { denseWarm > 0.01 || orangeDensity > 0.001 || lampRed > 0.001 || gold > 0.001 || lampGlow > 0.001 || shadowCool > 0.01 || skyTurn > 0.01 || greenTurn > 0.01 || greenCalm > 0.001 || leafTurn > 0.01 || pineTurn > 0.01 || skinTurn > 0.01 || vibrance > 0.001 || highlightWarmth > 0.01 || castFade > 0.001 || redDensity > 0.001 || lampWhites > 0.001 }

        static func ramp(_ v: Double, _ from: Double, _ to: Double) -> Double {
            let t = min(1, max(0, (v - from) / (to - from))); return t * t * (3 - 2 * t)
        }

        /// Lab in, Lab out (D65).
        func applyLab(_ l: Double, _ a0: Double, _ b0: Double) -> (Double, Double) {
            var a = a0, b = b0
            let chroma = (a * a + b * b).squareRoot()
            if castFade > 0, b > 0 {
                let keep = 1 - castFade * (1 - Self.ramp(l, 28, 50)) * (1 - Self.ramp(chroma, 11, 27))
                b *= keep; if a < 0 { a *= keep }                // olive goes with the yellow; reds stay
            }
            if highlightWarmth > 0 {
                let pale = Self.ramp(l, 45, 70) * (1 - Self.ramp(chroma, 5, 14)) * (1 - Self.ramp(l, 97, 100))
                b += highlightWarmth * pale
                a *= 1 - 0.5 * pale                             // toward cream, not pink or green
            }
            if shadowCool > 0 {
                b -= shadowCool * Self.ramp(l, 2, 12) * (1 - Self.ramp(l, 30, 58)) * (1 - Self.ramp(chroma, 12, 26)) * (b > 0 ? 1 : 0.3)
            }
            if denseWarm > 0 {
                b += denseWarm * Self.ramp(l, 1, 9) * (1 - Self.ramp(l, 58, 82)) * (1 - Self.ramp(b < 0 ? chroma : abs(a), 9, 22)) * (1 - Self.ramp(b, 0, 14))
            }
            // Grey concrete the camera saw as neutral printed green, more so the darker it got (a* -0.6 to -3 across one car park): the roll's
            // drift tinted it and the vibrance below, meant for muted colours, nearly doubled the tint. A lab takes such a cast out.
            let tinge = greyGreen > 0 && a < 0 ? (1 - Self.ramp(chroma, 6, 15)) * (1 - Self.ramp(-b, 0, 4)) : 0
            a *= 1 - greyGreen * tinge
            let green = a
            if vibrance > 0 {
                let c = (a * a + b * b).squareRoot()
                let skin = a > 0 && b > 0 ? 1 - 0.5 * Self.ramp(min(a / b, b / a), 0.4, 0.7) : 1
                // a pink or lavender tinge in a grey is a cast to a lab, not a colour to bring out
                let lavender = a > 0 ? Self.ramp((a - b) / max(c, 1e-6), 0, 0.7) * (1 - Self.ramp(c, 8, 20)) : 0
                let g = 1 + vibrance * skin * (1 - lavender) * Self.ramp(l, 5, 25) * min(1, c / 6) * (1 - Self.ramp(c, 14, 44))
                a *= g; b *= g
                if greyGreen > 0 { a += (green - a) * tinge }
            }
            return (a, b)
        }

        /// Dye density, Lab in and out. In 11 real scans strong reds sit at L* 20-45, chroma 35-50, and lean to orange as they
        /// lighten; the model printed them at L* 45-60, chroma 70-90, turning pink: coral, with the shading washed out.
        func deepen(_ l0: Double, _ a0: Double, _ b0: Double) -> (Double, Double, Double) {
            var l = l0, c = (a0 * a0 + b0 * b0).squareRoot(), h = atan2(b0, a0) * 180 / .pi
            guard c > 1e-6 else { return (l0, a0, b0) }
            if lampWhites > 0, b0 > 0 {
                // White things turn yellow under a lamp, skin and wood orange: only the yellow is taken back,
                c *= 1 - lampWhites * Self.ramp(h, 55, 72) * (1 - Self.ramp(h, 100, 120)) * Self.ramp(l, 38, 58)
                    * (1 - Self.ramp(l, 88, 97)) * (1 - Self.ramp(c, 22, 44))
                // and light oranges lean to gold rather than salmon
                let gold = 0.9 * lampWhites * Self.ramp(l, 38, 62) * Self.ramp(h, 25, 42) * Self.ramp(c, 20, 40)
                if h < 58 { h += gold * (58 - h) }
            }
            if lampRed > 0, h > 54, h < 130 {
                // Pale warm things in indoor scans hold about as much red as yellow at L* 25-60 (a* 13-18, b* 14-17); the model
                // held a third to a half as much (a* 5-9, b* 16-26), which reads olive. Colour strength and greens stay.
                h -= lampRed * (h - 54) * (1 - Self.ramp(h, 85, 130)) * Self.ramp(l, 3, 13) * (1 - Self.ramp(l, 48, 72)) * (1 - Self.ramp(c, 30, 52))
                    * (1 - (1 - Self.ramp(c, 5, 14)) * (1 - Self.ramp(l, 20, 32)))         // a near-black isn't olive: leave it neutral
            }
            if lampRed > 0, h > -40, h < 110 { c *= 1 - 0.5 * (1 - Self.ramp(l, 6, 17)) }        // the deepest shadows let go of the lamp's colour
            if gold > 0, h > 36, h < 92 {
                // In 28 lamp-lit scans warm colours sit near hue 60 at L* 20-40, 71 at 40-60, 82 at 60-80 and 93 above, and 18 of
                // pumpkins in daylight follow the same curve (55, 62, 68, 77), so it is the film, not the lamp. The model held them at 61.
                let target = 58 + 14 * Self.ramp(l, 38, 58) + 20 * Self.ramp(l, 55, 90)
                // Skin stays out of it: under a lamp it reads hue 53-58 here, and 34-53 in the scans, never yellow. Walls start at 64, and
                // pumpkins and painted wood are far stronger in colour, so either of those lets the turn in.
                let takes = max(Self.ramp(h, 46, 74), 0.6 * Self.ramp(c, 40, 80) * Self.ramp(h, 36, 56))
                if h < target { h += gold * (1 + goldTop * Self.ramp(l, 55, 78)) * (target - h) * takes }
                // and the same light turns red-brown as it dims (hue 60 at L* 20-40 where the model had 64)
                let deep = 53 + 9 * Self.ramp(l, 14, 44)
                if umber > 0, h > deep { h += umber * (deep - h) * (1 - Self.ramp(h, 74, 92)) * (1 - Self.ramp(l, 44, 62)) * Self.ramp(c, 12, 26) }
            }
            if orangeDensity > 0, h > 36, h < 100 {
                let deep = orangeDensity * Self.ramp(h, 36, 48) * (1 - Self.ramp(h, 74, 100)) * Self.ramp(c, 22, 42) * Self.ramp(l, 10, 28) * (1 - Self.ramp(l, 72, 90))
                l *= 1 - 0.1 * deep; c *= 1 + 0.05 * deep * (1 - Self.ramp(c, 58, 80))
            }
            if lampGlow > 0, h > 40, h < 110 {
                // Bright lamp light passes through strong yellow before it burns out: chroma 41 at L* 60-75 and 29 at 75-88, not 36 and 22.
                c *= 1 + lampGlow * Self.ramp(l, 52, 72) * (1 - Self.ramp(l, 88, 97)) * Self.ramp(c, 6, 16) * (1 - Self.ramp(c, 45, 65))
            }
            if greenTurn > 0 || greenCalm > 0 || leafTurn > 0, h > 88, h < 165 {
                // 77 scans full of foliage: hue 117/112/108 at L* 25-40/40-55/55-70, chroma 22-26; the model gave 110/108/103 and 27-43.
                let green = Self.ramp(h, 88, 116) * (1 - Self.ramp(h, 135, 160))
                h += greenTurn * green * Self.ramp(c, 4, 12)
                if c > 22 { c -= greenCalm * green * (c - 22) }
                // Yellowish leaves (not dry grass) turn toward plain green, hue ~120, as in the scans; deep greens stay, or shade goes teal.
                h += leafTurn * Self.ramp(h, 98, 111) * (1 - Self.ramp(h, 111, 131)) * Self.ramp(c, 6, 14)
            }
            if pineTurn > 0, h > 80, h < 122 {
                // Pines and lawns: the camera sees hue 102-120, the model printed 90-102 (mustard); greens in the scans sit at 110. Reeds
                // and dry grass are under 85, and bright yellow things stronger or lighter: both stay.
                h += pineTurn * Self.ramp(h, 81, 93) * (1 - Self.ramp(h, 97, 121)) * Self.ramp(c, 8, 18) * (1 - Self.ramp(c, 40, 60)) * (1 - Self.ramp(l, 66, 82))
            }
            if skyTurn > 0, h < 0 {
                let blue = Self.ramp(h, -128, -112) * (1 - Self.ramp(h, -88, -60))
                // weak blues sit at hue 244, strong ones at 250-257
                h -= (skyTurn + skyWeakTurn * (1 - Self.ramp(c, 14, 26))) * blue * Self.ramp(c, 3, 9)
                // Film's blue fades as a sky gets lighter: the strongest tenth of it holds chroma 22 at L* 55, 19 at 75, 16 at 85 in 90 scans.
                let most = 27 - 11 * Self.ramp(l, 55, 90)
                if skyPale > 0, c > most { c -= skyPale * blue * Self.ramp(l, 50, 68) * (c - most) }
            }
            if redDensity > 0 {
                let red = redDensity * Self.ramp(h, -25, 5) * (1 - Self.ramp(h, 37, 49)) * Self.ramp(c, 28, 58)
                if red > 0 {
                    let target = 28 + 16 * Self.ramp(l, 15, 65)
                    if h < target { h += red * 0.75 * (target - h) }
                    l *= 1 - 0.2 * red
                    if c > 42 { c -= red * 0.4 * (c - 42) }
                }
            }
            // Daylight skin: 31 faces in the scans sit at hue 54, chroma 24; the model gave 30-45 and 34-44 (sunburnt). Strong reds
            // (berries, paint) are left alone. After the reds' density, so a face keeps its lightness. Those faces are mostly fair, and
            // the darker ones hold more colour (28-44), so only a little of it is taken.
            if skinTurn > 0 {
                let skin = Self.ramp(l, 20, 42) * Self.ramp(c, 5, 15) * (1 - Self.ramp(c, 46, 66)) * Self.ramp(h, -22, 16)
                c -= skinCalm * skin * (1 - Self.ramp(h, 56, 74)) * max(0, c - 22)
                h += skinTurn * skin * (1 - Self.ramp(h, 38, 64))
            }
            return (l, c * cos(h * .pi / 180), c * sin(h * .pi / 180))
        }

        /// Linear sRGB in and out; lightness kept except in strong reds.
        func apply(_ rgb: [Double]) -> [Double] {
            Self.lab(rgb) { l, a, b in let (a1, b1) = applyLab(l, a, b); return deepen(l, a1, b1) }
        }
        /// A change made in Lab to a linear sRGB colour.
        static func lab(_ rgb: [Double], _ change: (Double, Double, Double) -> (Double, Double, Double)) -> [Double] {
            func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16.0 / 116 }
            func inv(_ t: Double) -> Double { t > 6.0 / 29 ? t * t * t : (t - 16.0 / 116) / 7.787 }
            let r = rgb[0], g = rgb[1], b = rgb[2]
            let x = f((0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047), y = f(0.2126729 * r + 0.7151522 * g + 0.0721750 * b)
            let z = f((0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883)
            let (l, a2, b2) = change(116 * y - 16, 500 * (x - y), 200 * (y - z)), y2 = (l + 16) / 116
            let X = inv(y2 + a2 / 500) * 0.95047, Y = inv(y2), Z = inv(y2 - b2 / 200) * 1.08883
            return [3.2404542 * X - 1.5371385 * Y - 0.4985314 * Z, -0.9692660 * X + 1.8760108 * Y + 0.0415560 * Z,
                    0.0556434 * X - 0.2040259 * Y + 1.0572252 * Z]
        }
    }

    /// Mid-tone contrast, as a gain on linear light: tones around `pivot` (L*, the frame's own middle) are spread
    /// apart (slope 1 + `amount` there), those near black and white stay where they are, and so does the frame's brightness. Lightness only, so a colourful frame gets no louder.
    static func contrastGain(_ y: Double, _ amount: Double, pivot: Double = 44) -> Double {
        guard amount > 0, y > 1e-5 else { return 1 }
        let l = 116 * (y > 0.008856 ? cbrt(y) : 7.787 * y + 16.0 / 116) - 16, x = (l - pivot) / 100
        let l2 = max(0, l + 100 * amount * x * exp(-(x / 0.22) * (x / 0.22)) * min(1, l / 15)), f = (l2 + 16) / 116
        return (f > 6.0 / 29 ? f * f * f : (f - 16.0 / 116) / 7.787) / y
    }

    /// The lift as a colour cube in gamma-encoded RGB: each colour scaled by lift^weight(its luminance), so hues
    /// keep their ratios. Then warm colours (red over blue) lose chroma toward black: all but `shadowWarmth` of it by
    /// L* 12, none above L* 45. Real Gold 200 scans hold their dark areas near neutral (b* about 0 below L* 8, 6 near
    /// L* 12) where the model kept lamp shadows, soil and bark at 2-3x that. Cool shadows, which real scans show, stay.
    static func liftCube(_ lift: Double, toe: Double = 0.02, contrast: Double = 0, pivot: Double = 44, shadowWarmth: Double = 1,
                         top: Double = 100, raise: Double = 0, white: Double = 100, tint: Tint = Tint(), dimension n: Int = 33) -> Data {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func enc(_ v: Double) -> Double { let v = max(0, v); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        var cube = [Float](repeating: 0, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let rgb = [r, g, b].map { lin(Double($0) / Double(n - 1)) }
            let y = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
            let k = pow(lift, liftWeight(y, toe: toe)), k2 = contrastGain(y * k, contrast, pivot: pivot)
            let o = ((b * n + g) * n + r) * 4
            var out = rgb.map { $0 * k * k2 }
            if shadowWarmth < 1 {
                let y1 = y * k * k2, l = 116 * (y1 > 0.008856 ? cbrt(y1) : 7.787 * y1 + 16.0 / 116) - 16
                let s = min(1, max(0, (45 - l) / 33)), dark = s * s * (3 - 2 * s)
                let warm = min(1, max(0, (out[0] - out[2]) / max(0.25 * y1, 1e-6)))
                let keep = 1 - (1 - shadowWarmth) * dark * warm
                out = out.map { y1 + ($0 - y1) * keep }
            }
            if raise > 0 || white < 100 {
                let y1 = 0.2126 * out[0] + 0.7152 * out[1] + 0.0722 * out[2], l = 116 * cbrt(max(y1, 1e-9)) - 16
                if l > highlightStart(top) {
                    let l2 = highlight(min(100, l), top: top, raise: raise, white: white), f = (l2 + 16) / 116, k3 = f * f * f / y1
                    out = out.map { $0 * (k3 > 1 ? min(k3, max(1, 0.99 / max(out[0], out[1], out[2]))) : k3) }     // a blue sky isn't pushed past its blue
                }
            }
            if tint.isActive { out = tint.apply(out) }
            for c in 0..<3 { cube[o + c] = Float(min(1, enc(out[c]))) }
            cube[o + 3] = 1
        } } }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Where the lab's colour stands at a moment, ±1 each way: a new random point every ten minutes, eased between them.
    static func rollDrift(_ milliseconds: UInt64) -> (warm: Double, tint: Double) {
        func point(_ n: UInt64) -> (Double, Double) {
            var z = n &* 0xD134_2543_DE82_EF95 &+ 0x2545_F491_4F6C_DD1D
            func unit() -> Double {
                z &+= 0x9E37_79B9_7F4A_7C15
                var x = z
                x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
                x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
                return Double((x ^ (x >> 31)) >> 11) / Double(1 << 53)
            }
            return (unit() + unit() - 1, unit() + unit() - 1)                   // triangular
        }
        let span: UInt64 = 600_000, a = point(milliseconds / span), b = point(milliseconds / span + 1)
        let x = Double(milliseconds % span) / Double(span), t = x * x * (3 - 2 * x)
        return (a.0 + (b.0 - a.0) * t, a.1 + (b.1 - a.1) * t)
    }

    /// 1 where a colour could be pale blue sky, 0 elsewhere (in a strong blue sky branches stand out by themselves, and lost colour
    /// showed as a pale outline).
    static func skyBesideCube(dimension n: Int = 33) -> Data {
        labCube(n) { l, a, b in
            let most = 7 + max(0, l - 75)                       // the brighter, the bluer sky may be; blue water and dusk are bluer than that
            let v = Tint.ramp(l, 72, 80) * Tint.ramp(-b, 3, 8) * Tint.ramp(-b - a, 0, 4) * (1 - Tint.ramp((a * a + b * b).squareRoot(), most - 4, most + 2))
            return (v, v, v)
        }
    }
    /// Takes `share` of the blue off weak blues; strong ones (paint, cloth) stay.
    static func twigBlueCube(_ share: Double, dimension n: Int = 33) -> Data {
        func enc(_ v: Double) -> Double { let v = min(1, max(0, v)); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return labCube(n, give: { rgb in
            let o = Tint.lab(rgb.map(lin)) { l, a, b in
                let k = share * (1 - Tint.ramp((a * a + b * b).squareRoot(), 22, 42)) * Tint.ramp(-b, 0, 5); return (l, a * (1 - k), b * (1 - k))
            }
            return (enc(o[0]), enc(o[1]), enc(o[2]))
        })
    }
    /// A colour cube from a rule on the Lab colour of each encoded RGB corner (or on the RGB itself with `give`).
    private static func labCube(_ n: Int, give: (([Double]) -> (Double, Double, Double))? = nil,
                                _ rule: (Double, Double, Double) -> (Double, Double, Double) = { ($0, $1, $2) }) -> Data {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var cube = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let rgb = [r, g, b].map { Double($0) / Double(n - 1) }; var v = (0.0, 0.0, 0.0)
            if let give { v = give(rgb) } else { _ = Tint.lab(rgb.map(lin)) { l, a, b in v = rule(l, a, b); return (l, a, b) } }
            let o = ((b * n + g) * n + r) * 4
            cube[o] = Float(v.0); cube[o + 1] = Float(v.1); cube[o + 2] = Float(v.2)
        } } }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }
    /// Lab in and out: weak blues, cyans and violets from the mid-tones up go to the faint warmth pale tones have beside a white sky.
    static func calmFringe(_ l: Double, _ a: Double, _ b: Double, _ k: Double, to rest: Double = 2) -> (Double, Double) {
        guard b < rest else { return (a, b) }
        func ramp(_ v: Double, _ from: Double, _ to: Double) -> Double { let t = min(1, max(0, (v - from) / (to - from))); return t * t * (3 - 2 * t) }
        let w = k * ramp(l, 28, 48) * (1 - ramp((a * a + b * b).squareRoot(), 27, 42))
        return (a * (1 - 0.7 * w * ramp(-b, -rest, 2)), b + w * (rest - b))
    }
    /// How much a print colour (gamma-encoded) is that of a clear or hazy blue sky.
    static func blueSkyCube(_ n: Int) -> Data {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        var cube = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            var w = 0.0
            _ = Tint.lab([r, g, b].map { lin(Double($0) / Double(n - 1)) }) { l, a, bb in
                w = min(1, max(0, (l - 50) / 12)) * min(1, max(0, (-bb - 3) / 4)); return (l, a, bb)
            }
            let o = ((b * n + g) * n + r) * 4
            for c in 0..<3 { cube[o + c] = Float(w) }
        } } }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }
    /// Half the gain per channel that gives white the tint of an open sky of this print colour (or, `inverse`, that takes it out).
    /// Tints are held to those of a white or hazy sky, so a stray colour can't be spread.
    static func skyTint(_ l: Double, _ a: Double, _ b: Double, _ k: Double) -> [Double] {
        let white = Tint.lab([1, 1, 1]) { _, _, _ in (94, k * min(3, max(-3, a)), k * min(8, max(-7, b))) }
        let y = 0.2126729 * white[0] + 0.7151522 * white[1] + 0.0721750 * white[2]
        return white.map { $0 / y }
    }
    static func skyTintCube(_ k: Double, inverse: Bool = false) -> Data {
        labCube(33) { l, a, b in
            let t = skyTint(l, a, b, k).map { 0.5 * (inverse ? 1 / $0 : $0) }
            return (t[0], t[1], t[2])
        }
    }
    static func fringeCube(_ k: Double, deepen: Double = 0, to rest: Double = 2, dimension n: Int = 33) -> Data {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func enc(_ v: Double) -> Double { let v = min(1, max(0, v)); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        var cube = [Float](repeating: 1, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let out = Tint.lab([r, g, b].map { lin(Double($0) / Double(n - 1)) }) { l, a, b in
                let q = calmFringe(l, a, b, k, to: rest)
                return (l - deepen * Tint.ramp(l, 8, 30) * (1 - Tint.ramp(l, 50, 84)), q.0, q.1)
            }
            let o = ((b * n + g) * n + r) * 4
            for c in 0..<3 { cube[o + c] = Float(enc(out[c])) }
        } } }
        return cube.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Trilinear lookup in a float RGBA colour cube (red fastest), input 0–1 per channel.
    private func sampleCube(_ t: [Float], _ n: Int, _ x: [Double]) -> [Double] {
        let p = x.map { $0 * Double(n - 1) }
        let i = p.map { min(n - 2, max(0, Int($0))) }
        let f = (0..<3).map { p[$0] - Double(i[$0]) }
        var out = [0.0, 0, 0]
        for corner in 0..<8 {
            let dr = corner & 1, dg = (corner >> 1) & 1, db = (corner >> 2) & 1
            let wgt = (dr == 1 ? f[0] : 1 - f[0]) * (dg == 1 ? f[1] : 1 - f[1]) * (db == 1 ? f[2] : 1 - f[2])
            let o = (((i[2] + db) * n + (i[1] + dg)) * n + (i[0] + dr)) * 4
            for ch in 0..<3 { out[ch] += wgt * Double(t[o + ch]) }
        }
        return out
    }

    /// Std of unit white noise blurred by a Gaussian of `sigma` pixels (continuous limit, with the pixel's own size).
    private func blurredNoiseStd(_ sigma: Double) -> Double {
        guard sigma > 0.3 else { return 1 }
        return 1 / (2 * Double.pi.squareRoot() * (sigma * sigma + 1.0 / 12).squareRoot())
    }

    // MARK: lab correction (CPU, on a small copy)

    /// Per-layer filtration in density units: pulls the average colour of near-neutral areas part-way to grey.
    func labFiltration(_ logH: CIImage, context: CIContext, shift: Double = 0) -> [Double] {
        let e = logH.extent
        let k = min(1, 160 / max(e.width, e.height))
        let small = averaged(logH, scale: k)
        let r = small.extent.integral, w = Int(r.width), h = Int(r.height)
        guard w > 4, h > 4 else { return [0, 0, 0] }
        guard let px = Self.readBack(small, r, context: context) else { return [0, 0, 0] }
        return labFiltration(logH: px, count: w * h, shift: shift)
    }

    /// The same, from RGBA log-exposure pixels (exposed for tests).
    func labFiltration(logH px: [Float], count: Int, shift: Double = 0) -> [Double] {
        var dev: [[Double]] = []
        dev.reserveCapacity(count)
        for i in 0..<min(count, px.count / 4) {
            // camera frames can hold the odd non-finite value (a hot pixel, a decode edge): it doesn't vote
            guard (0..<3).allSatisfy({ px[i * 4 + $0].isFinite }) else { continue }
            let d = (0..<3).map { density(Double(px[i * 4 + $0]) + shift, layer: $0) - c.dRef[$0] }
            if d.allSatisfy({ abs($0) < 0.6 }) { dev.append(d) }        // skip clipped highlights and deep shadows
        }
        guard dev.count > 20 else { return [0, 0, 0] }
        // only near-neutral areas vote, so a red hat or pink drapes aren't "corrected" away
        let spreads = dev.map { $0.max()! - $0.min()! }.sorted()
        let cut = spreads[Int(Double(spreads.count - 1) * 0.4)]
        let neutral = dev.filter { $0.max()! - $0.min()! <= cut }
        let avg = (0..<3).map { k in median(neutral.map { $0[k] }) }
        let mean = avg.reduce(0, +) / 3
        let f = avg.map { ($0 - mean) * c.labAmount }
        return f.allSatisfy(\.isFinite) ? f.map { min(0.5, max(-0.5, $0)) } : [0, 0, 0]
    }

    /// The lab correction for a grey card (0.18) under a light of this colour (per-channel gains from daylight):
    /// the same measure as `labFiltration`, on a frame that is all grey card.
    func greyFiltration(_ cast: [Double]) -> [Double] {
        let table = lutA.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        let x = cast.map { pow(min(1, max(0, 0.18 * $0 / c.sceneMax)), 0.25) }
        let e = sampleCube(table, c.lutDimension, x)
        let lh0 = c.logH[0], lhR = c.logH[1] - c.logH[0]
        let d = (0..<3).map { density(e[$0] * lhR + lh0, layer: $0) - c.dRef[$0] }
        let mean = d.reduce(0, +) / 3
        let f = d.map { ($0 - mean) * c.labAmount }
        return f.allSatisfy(\.isFinite) ? f.map { min(0.5, max(-0.5, $0)) } : [0, 0, 0]
    }

    /// Status-M density of a film layer at log exposure `lh` (the datasheet curve, extended).
    func density(_ lh: Double, layer: Int) -> Double {
        let xs = c.curveLogH, ys = c.curveDensity[layer]
        guard lh.isFinite else { return ys[0] }
        if lh <= xs[0] { return ys[0] }
        if lh >= xs[xs.count - 1] { return ys[ys.count - 1] }
        let t = (lh - xs[0]) / (xs[1] - xs[0])
        let i = min(xs.count - 2, Int(t)), f = t - Double(i)
        return ys[i] * (1 - f) + ys[i + 1] * f
    }

    // MARK: helpers

    private func cube(_ img: CIImage, _ data: Data, _ dimension: Int) -> CIImage {
        let f = CIFilter.colorCube()
        f.inputImage = img
        f.cubeDimension = Float(dimension)
        f.cubeData = data
        return f.outputImage ?? img
    }

    private func clamp01(_ img: CIImage) -> CIImage {
        img.applyingFilter("CIColorClamp", parameters: ["inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                                                       "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)])
    }

    /// A different blur per channel (each layer spreads light by its own amount).
    private func perChannelBlur(_ img: CIImage, sigmas s: [Double], extent: CGRect) -> CIImage {
        let parts = (0..<3).map { k -> CIImage in
            var rows = [[0.0, 0, 0], [0, 0, 0], [0, 0, 0]]; rows[k][k] = 1
            return colorMatrix(blur(img, sigma: s[k], extent: extent), rows: rows)
        }
        return add(parts[0], onto: add(parts[1], onto: parts[2]))
    }

    /// Pixels (RGBA, working space) of an opaque image, or nil. Now and then the GPU drops a render without an error (it is busy, or
    /// short of memory) and the pixels come back empty: taken at face value, grain measured as nothing was then printed many
    /// times too strong. So an empty answer is asked for again, and the last time from the processor.
    static func readBack(_ img: CIImage, _ bounds: CGRect, context: CIContext) -> [Float]? {
        let w = Int(bounds.width), h = Int(bounds.height)
        guard w > 0, h > 0 else { return nil }
        for attempt in 0..<4 {
            var px = [Float](repeating: .nan, count: w * h * 4)
            let ctx = attempt < 3 ? context : CIContext(options: [.useSoftwareRenderer: true, .cacheIntermediates: false,
                                                                  .workingColorSpace: context.workingColorSpace ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
            ctx.render(img, toBitmap: &px, rowBytes: w * 16, bounds: bounds, format: .RGBAf, colorSpace: nil)
            if rendered(px) { return px }
            NSLog("PhysicalFilm: a %d×%d readback came back empty (try %d)", w, h, attempt + 1)
        }
        return nil
    }
    /// Whether RGBA pixels of an opaque image really arrived: nearly all opaque (a resampled edge may be see-through).
    static func rendered(_ px: [Float]) -> Bool {
        var opaque = 0
        for i in stride(from: 3, to: px.count, by: 4) where px[i] > 0.5 { opaque += 1 }
        return opaque * 10 > px.count / 4 * 9
    }

    private func average(_ img: CIImage, context: CIContext) -> [Double]? {
        let f = CIFilter.areaAverage(); f.inputImage = img; f.extent = img.extent
        guard let out = f.outputImage else { return nil }
        guard let px = Self.readBack(out, CGRect(x: 0, y: 0, width: 1, height: 1), context: context) else { return nil }
        return px.prefix(3).map(Double.init)
    }

    private func blur(_ img: CIImage, sigma: Double, extent: CGRect) -> CIImage {
        guard sigma > 0.3 else { return img }
        // Cropped first: a colour matrix with a bias has no edge (its outside is opaque black), so there was nothing to
        // clamp and the blur pulled that black into the frame's outermost pixels.
        return img.cropped(to: extent).clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: extent)
    }

    private func diag(_ v: Double) -> [[Double]] { [[v, 0, 0], [0, v, 0], [0, 0, v]] }

    /// Per-channel scale and offset, alpha kept.
    private func matrix(_ img: CIImage, scale s: [Double], bias b: [Double], opaque: Bool = false) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: s[0], y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: s[1], z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: s[2], w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: opaque ? 0 : 1),
            "inputBiasVector": CIVector(x: b[0], y: b[1], z: b[2], w: opaque ? 1 : 0)])
    }

    /// A full 3×3 colour matrix (rows = output channels), opaque.
    private func colorMatrix(_ img: CIImage, rows r: [[Double]]) -> CIImage {
        img.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: r[0][0], y: r[0][1], z: r[0][2], w: 0),
            "inputGVector": CIVector(x: r[1][0], y: r[1][1], z: r[1][2], w: 0),
            "inputBVector": CIVector(x: r[2][0], y: r[2][1], z: r[2][2], w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    /// Adds two opaque images, negative values included. (Core Image stores colour premultiplied, so a transparent
    /// overlay would carry no colour, and the blend modes clamp below zero. Addition sums alpha too: 1 + 1 = 2,
    /// which halves the colour when read back, so double it and set alpha to 1.)
    private func add(_ top: CIImage, onto base: CIImage) -> CIImage {
        top.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: base])
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 2, y: 0, z: 0, w: 0), "inputGVector": CIVector(x: 0, y: 2, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 2, w: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)])
    }

    private func median(_ v: [Double]) -> Double {
        let s = v.sorted(); return s.isEmpty ? 0 : s[s.count / 2]
    }
}

/// A tiny lock-protected box (the film tables are shared across develops).
final class Locked<T>: @unchecked Sendable {
    private var value: T
    private let lock = NSLock()
    init(_ v: T) { value = v }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}
