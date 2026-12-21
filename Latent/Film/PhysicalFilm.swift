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
        let highlightBoost: Double?                       // how much brighter clipped lights really were (for glows)
        let underSaturationLoss: Double?                  // colour lost per stop of underexposure (thin negatives scan muddy)
        let warmSaturationLoss: Double?                   // colour lost under warm lamplight (its blue layer is starved)
        let underGrainGain: Double?                       // extra grain per stop of underexposure (thin negatives)
        let rollVariation: [Double]?                      // per-frame lab drift, density: [amber-blue, green-magenta]
        let labKeepWarm: Double?                          // share of a warm light's red-blue cast the lab leaves in
        let midFloor: Double?                         // scan luminance a well-lit frame's median is brought up to
        let skyCap: Double?                           // scan luminance the brightest tenth of a frame may reach
        let printGain: Double?                        // the roll's one scan gain for a normally exposed frame
        let printLatitude: Double?                    // stops the frame's own content may move it either way
        let labLatitude: Double?                      // density the frame's own colours may move the lab's correction
        let lensMicrons: Double, layerMicrons: [Double], scannerMicrons: Double, scanPixelMicrons: Double
        let sharpen: Double
        let grainRMS: Double, grainCloudMicrons: Double
        let grainShared: Double, grainFloor: Double, grainPower: Double, grainFade: Double
        let grainScanGain: [[Double]]          // [microns per pixel, how the scanner's blur and sharpening scale grain]
        let grainTextureMicrons: Double?       // pixel size of the real-grain texture (cut from lab scans)
        let grainTextureGain: Double?          // its strength against the fitted model's (calibrated on the output)
        let labAmount: Double
        let scanGamma: [Double]
        struct Style: Decodable { let contrast: Double; let white: Double }
        let whiteTarget: Double, whitePercentile: Double, blackTarget: Double, blackPercentile: Double
        let styles: [String: Style]
        let curveLogH: [Double], curveDensity: [[Double]]
        struct Test: Decodable { let scene: [Double]; let print: [Double] }
        let tests: [Test]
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
        let grain = grain * (1 + (c.underGrainGain ?? 0) * min(2, max(0, underexposure)))
        let extent = scene.extent
        var img = scene
        // The camera sensor's colour noise is not light the film would ever see, and film lifts shadows enough to
        // show it as coloured specks: keep the luminance as captured and blur only the colour (rgb − Y) by the
        // noise's size. Film carries little colour detail anyway (dye clouds, the scan's colour resolution).
        if chromaNoisePixels > 0.3 {
            let luma = [0.2126, 0.7152, 0.0722]
            let y = colorMatrix(img, rows: [luma, luma, luma])
            let chroma = add(colorMatrix(y, rows: diag(-1)), onto: img)
            img = add(blur(chroma, sigma: chromaNoisePixels, extent: extent), onto: y).cropped(to: extent)
        }

        // Lens flare: light scattered inside the lens lifts the frame by ~1% of its average.
        if c.lensFlare > 0, let mean = average(img, context: context) {
            let k = c.lensFlare
            img = matrix(img, scale: [1 / (1 + k), 1 / (1 + k), 1 / (1 + k)],
                         bias: [k * mean[0] / (1 + k), k * mean[1] / (1 + k), k * mean[2] / (1 + k)])
        }
        // The camera lens: film never sees the phone's pixel-sharp image.
        img = blur(img, sigma: c.lensMicrons / um, extent: extent)
        // A film camera's simple lens spreads a little of all light into a soft glow (spherical aberration and
        // scatter), seen as a bloom around lamps and bright windows. The phone's lens has its own, smaller glow
        // already, so this is the extra that real Gold scans show: energy kept, so only bright edges change.
        // Clipped light: the capture stops at its white, but a bulb or street lamp is often hundreds of times brighter,
        // and film records all of it, so its glows (lens and halation) are far stronger than the clipped pixels alone
        // would make. Small clipped spots (lights) are taken as `highlightBoost` times brighter for the glows only;
        // large clipped areas (a lit wall, white paper) are surfaces, not lights, and are left as they are.
        var light = img
        if let b = c.highlightBoost, b > 0, let clip = clipLuminance, clip > 0 {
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
            light = add(matrix(spots, scale: [b * clip, b * clip, b * clip], bias: [0, 0, 0]), onto: img).cropped(to: extent)
        }
        if let g = c.lensGlow, g > 0, let r = c.lensGlowMicrons, r > 0 {
            let spread = blur(light, sigma: r / um, extent: extent)
            img = matrix(add(matrix(spread, scale: [g, g, g], bias: [0, 0, 0]), onto: img),
                         scale: [1 / (1 + g), 1 / (1 + g), 1 / (1 + g)], bias: [0, 0, 0])
        }
        // Halation: light through the emulsion reflects off the film base and comes back into the red layer first.
        let h = c.halation
        if h.contains(where: { $0 > 0 }) {
            let red = colorMatrix(light, rows: [[1, 0, 0], [1, 0, 0], [1, 0, 0]])
            let spread = blur(red, sigma: c.halationReachMicrons / um, extent: extent)
            let glow = colorMatrix(spread, rows: [[h[0], 0, 0], [0, h[1], 0], [0, 0, h[2]]])
            img = matrix(add(glow, onto: img), scale: h.map { 1 / (1 + $0) }, bias: [0, 0, 0])
        }

        // Table A: scene light -> log exposure of each layer (spectral: the light's estimated spectrum through
        // Gold 200's measured sensitivities). Input encoded like Latent's negatives: (scene / 16) ^ 0.25.
        let lh0 = c.logH[0], lhR = c.logH[1] - c.logH[0]
        var logH = matrix(cube(clamp01(img.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -log2(c.sceneMax)]))
                                .applyingFilter("CIGammaAdjust", parameters: ["inputPower": 0.25]), lutA, c.lutDimension),
                          scale: [lhR, lhR, lhR], bias: [lh0, lh0, lh0])
        // Light spreads sideways inside each layer, the red (deepest) layer most.
        logH = perChannelBlur(logH, sigmas: c.layerMicrons.map { $0 / um }, extent: extent)
        if stopAfter == 1 { return logH }

        // Development. Inhibitors released where a layer develops hold back the others (interimage: more accurate
        // colour) and the same layer nearby (adjacency: edges sharpen). Both act on log exposure within the range
        // where development happens.
        let n = logH.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: c.toe, y: c.toe, z: c.toe, w: 0),
            "inputMaxComponents": CIVector(x: c.shoulder, y: c.shoulder, z: c.shoulder, w: 1)])
        let near = blur(n, sigma: c.interimageReachMicrons / um, extent: extent)
        let wide = blur(n, sigma: c.adjacencyReachMicrons / um, extent: extent)
        let inter = colorMatrix(near, rows: c.interimage.map { $0.map { -$0 } })
        let edges = add(colorMatrix(n, rows: diag(c.adjacency)), onto: colorMatrix(wide, rows: diag(-c.adjacency)))
        logH = add(edges, onto: add(inter, onto: logH))

        logH = logH.cropped(to: extent)
        if stopAfter == 2 { return logH }

        // Table S: the scanner reads the negative through narrow red, green and blue LEDs (density per channel).
        let d0 = c.scanDensity[0], dR = c.scanDensity[1] - c.scanDensity[0]
        let readEncoded = cube(clamp01(matrix(logH, scale: [1 / lhR, 1 / lhR, 1 / lhR],
                                              bias: [-lh0 / lhR, -lh0 / lhR, -lh0 / lhR])), lutS, c.scanDimension)
        if stopAfter == 3 { return readEncoded }
        var read = matrix(readEncoded, scale: [dR, dR, dR], bias: [d0, d0, d0])
        // Grain lives in the developed dye: zero-mean noise in the density the scanner reads (so its strength never
        // shifts brightness or colour), growing with density as fitted to real scans. Most of it is shared by the
        // three channels (each dye cloud also absorbs its neighbours' colours); the rest is each layer's own. Its
        // size follows Selwyn's law from its value at the scan's pixel size.
        var scannedGrain: CIImage? = nil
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
                shaped = real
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
            let product = lifted.applyingFilter("CIMultiplyBlendMode", parameters: [kCIInputBackgroundImageKey: ampUnit])
            let grainImage = add(matrix(ampUnit, scale: top.map { -8 * $0 }, bias: [0, 0, 0]),
                                 onto: matrix(product, scale: top.map { 16 * $0 }, bias: [0, 0, 0]))
            if stopAfter == 9 { return grainImage }
            if grainTexture != nil, c.grainTextureMicrons != nil { scannedGrain = grainImage }
            else { read = add(grainImage, onto: read).cropped(to: extent) }
        }
        // The lab's colour correction, measured from near-neutral areas (in density, subtracted).
        // Measured as if normally exposed: a film camera's underexposure thins the negative, and the toe squeezes each
        // layer's density differently (under a warm lamp: red least, blue most), so measuring the thin negative would
        // take out the lamp's red but not its yellow and turn the frame olive.
        var f = labCorrection ? labFiltration(logH, context: context, shift: underexposure * log10(2)) : [0, 0, 0]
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
        // Frame-to-frame variation, as on a real roll: the lab's correction lands a little differently on each frame
        // (a touch warmer, cooler, greener or more magenta). Fixed per frame by `seed`, so a re-develop matches.
        if labCorrection, let v = c.rollVariation, v.count == 2 {
            var z = seed &+ 0x2545_F491_4F6C_DD1D
            func unit() -> Double {
                z &+= 0x9E37_79B9_7F4A_7C15
                var x = z
                x = (x ^ (x >> 30)) &* 0xBF58_476D_1CE4_E5B9
                x = (x ^ (x >> 27)) &* 0x94D0_49BB_1331_11EB
                return Double((x ^ (x >> 31)) >> 11) / Double(1 << 53)
            }
            let swing = v[0] * (unit() + unit() - 1), drift = v[1] * (unit() + unit() - 1)   // triangular, ±v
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
        if let scannedGrain { read = add(scannedGrain, onto: read).cropped(to: extent) }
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
        // Auto level: the scanner puts the frame's brightest areas near white and its darkest near black.
        guard autoLevel, let levels = levels(toEncoded(read, 1).cropped(to: extent), curve: curve, style: style, base: f.map { -$0 },
                                                  grainSD: grain > 0.001 ? c.grainRMS * grain * c.scanPixelMicrons / um * scanGain(um)
                                                      * (grainTexture != nil ? c.grainTextureGain ?? 1 : 1) : 0,
                                                  underexposure: underexposure, daylight: daylight, context: context) else {
            return thin(cube(toEncoded(read, 1), curve, c.curveDimension)).cropped(to: extent)
        }
        let scan = cube(toEncoded(read, levels.gain), curve, c.curveDimension)
        var printed = clamp01(matrix(scan, scale: levels.scale, bias: levels.bias))
        if levels.lift > 1.01 {
            printed = cube(printed.applyingFilter("CILinearToSRGBToneCurve"), Self.liftCube(levels.lift), 33)
                .applyingFilter("CISRGBToneCurveToLinear")
        }
        return thin(printed).cropped(to: extent)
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
        var px = [Float](repeating: 0, count: w * h * 4)
        context.render(small, toBitmap: &px, rowBytes: w * 16, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBAf, colorSpace: nil)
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

    /// The real-grain texture over `area` at `um` microns per pixel, as unit-std noise per channel. Two tilings
    /// (one turned 30°) are summed so the tile never visibly repeats; seeded, so a re-develop gets the same grain.
    private func realGrain(um: Double, seed: UInt64, area: CGRect, context: CIContext) -> CIImage? {
        guard let tex = grainTexture, let texUM = c.grainTextureMicrons else { return nil }
        let scale = texUM / um
        let decoded = matrix(tex, scale: [255.0 / 32, 255.0 / 32, 255.0 / 32], bias: [-4, -4, -4])
        let lanczos = CIFilter.lanczosScaleTransform()
        lanczos.inputImage = decoded; lanczos.scale = Float(scale); lanczos.aspectRatio = 1
        guard let small = lanczos.outputImage else { return nil }
        let side = small.extent.width
        func layer(_ angle: Double, _ salt: UInt64) -> CIImage {
            let v = seed &* 2654435761 &+ salt &* 40503
            let shift = CGAffineTransform(translationX: -CGFloat(v % 997) / 997 * side, y: -CGFloat((v / 997) % 991) / 991 * side)
            let tile = CIFilter.affineTile()
            tile.inputImage = small.cropped(to: CGRect(x: 0, y: 0, width: side, height: side))
            tile.transform = CGAffineTransform(rotationAngle: angle)
            return tile.outputImage!.transformed(by: shift).cropped(to: area)
        }
        let field = add(layer(0, 11), onto: layer(.pi / 6, 12))
        // measure what the two tilings and the resampling left (mean and std per channel) on a sample, and undo it
        let probe = CGRect(x: area.midX - 384, y: area.midY - 384, width: 768, height: 768).intersection(area)
        // (blend filters clip negatives: square the field lifted by 16, then take the lift back out)
        let lifted = matrix(field, scale: [1, 1, 1], bias: [16, 16, 16])
        guard let m = average(field.cropped(to: probe), context: context),
              let l2 = average(lifted.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: lifted]).cropped(to: probe), context: context)
        else { return nil }
        let sd = (0..<3).map { max(1e-3, (l2[$0] - 32 * m[$0] - 256 - m[$0] * m[$0]).squareRoot()) }
        return matrix(field, scale: sd.map { 1 / $0 }, bias: (0..<3).map { -m[$0] / sd[$0] }).cropped(to: area)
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

    /// The scanner's auto level, from a small copy of the encoded scanner reading (one GPU readback; the scan
    /// table is then applied on the CPU). White: the brightest 1% goes to ~97%, solved through the highlight
    /// shoulder, brightening up to 4×, never darkening. The white gain is a shift in density ahead of the scan table,
    /// which also moves each channel's film-base black by a different amount (a purple cast in black areas), so each
    /// channel's base is put back where it sits at gain 1, as a scanner sets black from the film base. Black: then
    /// the darkest 0.5% goes to near black (never lifting). Returns the gain and the per-channel matrix to apply.
    private func levels(_ encoded: CIImage, curve: Data, style: String, base baseDensity: [Double], grainSD: Double,
                        underexposure: Double, daylight: Double, context: CIContext)
        -> (gain: Double, scale: [Double], bias: [Double], lift: Double)? {
        let e = encoded.extent
        let k = min(1, 360 / max(e.width, e.height))
        let small = averaged(encoded, scale: k)
        let r = small.extent.integral, w = Int(r.width), h = Int(r.height)
        guard w > 4, h > 4 else { return nil }
        var px = [Float](repeating: 0, count: w * h * 4)
        context.render(small, toBitmap: &px, rowBytes: w * 16, bounds: r, format: .RGBAf, colorSpace: nil)
        var samples: [[Double]] = []
        samples.reserveCapacity(w * h)
        for i in 0..<(w * h) {
            let v = [Double(px[i * 4]), Double(px[i * 4 + 1]), Double(px[i * 4 + 2])]
            if v.allSatisfy(\.isFinite) { samples.append(v) }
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
            let sigma = (0..<3).map { k -> Double in
                let d = max(c.scanDensity[0] + x[k] * dR, 0)
                return grainSD * pow(d + c.grainFloor, c.grainPower) * d / (d + c.grainFade) / dR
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
        var midLift = 1.0
        if let floor = c.midFloor, underexposure < 0.5, daylight > 0.01 {
            let weight = (1 - max(0, underexposure) / 0.5) * min(1, daylight)
            let m = percentile(luminance(gain, grain: false), 50)
            let w = Self.liftWeight(m)
            if m > 1e-4, m < floor, w > 0.05 { midLift = pow(min(4, pow(floor / m, 1 / w)), weight) }   // up to 4, as the exposure was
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
        return (gain, scale, bias, midLift)
    }

    /// How much of the mid-tone lift a scan luminance takes: all of it in the low mids, fading to none at white
    /// (highlights keep their tone) and at black (the black point stays put).
    static func liftWeight(_ y: Double) -> Double {
        let t = min(1, max(0, y / 0.02)), fade = t * t * (3 - 2 * t)
        return fade * pow(max(0, 1 - y), 3)
    }

    /// The lift as a colour cube in gamma-encoded RGB: each colour scaled by lift^weight(its luminance), so hues
    /// keep their ratios.
    private static func liftCube(_ lift: Double, dimension n: Int = 33) -> Data {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func enc(_ v: Double) -> Double { let v = max(0, v); return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055 }
        var cube = [Float](repeating: 0, count: n * n * n * 4)
        for b in 0..<n { for g in 0..<n { for r in 0..<n {
            let rgb = [r, g, b].map { lin(Double($0) / Double(n - 1)) }
            let y = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
            let k = pow(lift, liftWeight(y))
            let o = ((b * n + g) * n + r) * 4
            for c in 0..<3 { cube[o + c] = Float(min(1, enc(rgb[c] * k))) }
            cube[o + 3] = 1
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
        var px = [Float](repeating: 0, count: w * h * 4)
        context.render(small, toBitmap: &px, rowBytes: w * 16, bounds: r, format: .RGBAf, colorSpace: nil)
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

    private func average(_ img: CIImage, context: CIContext) -> [Double]? {
        let f = CIFilter.areaAverage(); f.inputImage = img; f.extent = img.extent
        guard let out = f.outputImage else { return nil }
        var px = [Float](repeating: 0, count: 4)
        context.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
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
