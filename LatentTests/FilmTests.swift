import simd
import CoreImage
import XCTest
@testable import Latent

final class FilmCurveTests: XCTestCase {
    func testCurveIsMonotonicAndBounded() {
        for stock in FilmStock.all {
            var last = -1.0
            for i in 0...200 {
                let x = 0.18 * pow(2, Double(i - 100) / 10)       // -10 … +10 stops
                let y = LUT.curve(x, stock.contrast.y, stock.balance.y, stock.black.y, stock.white.y)
                XCTAssertGreaterThanOrEqual(y, last - 1e-9, "\(stock.id) curve dips at \(x)")
                XCTAssert((0...1).contains(y), "\(stock.id) out of range")
                last = y
            }
        }
    }

    func testMidGreyPrintsMidGrey() {
        for stock in FilmStock.all where !stock.isMonochrome {
            let y = LUT.transform(RGB(repeating: 0.18), stock)
            XCTAssert((0.35...0.65).contains(LUT.luma(y)), "\(stock.id) mid grey prints at \(y)")
        }
    }

    func testMonochromeStocksAreNeutral() {
        // Neutral-paper monochromes only (toned ones, like Umber, are warm on purpose).
        for stock in FilmStock.all where stock.isMonochrome && stock.white.x == stock.white.z {
            let y = LUT.transform(RGB(0.6, 0.2, 0.1), stock)
            XCTAssertEqual(y.x, y.y, accuracy: 0.03); XCTAssertEqual(y.y, y.z, accuracy: 0.03)
        }
    }

    /// Bright skies keep their colour instead of fading to the print white.
    func testBrightSkyStaysBlue() {
        let sky = RGB(0.35, 0.6, 1.4)   // a bright blue sky, about +2.5 stops
        for stock in [FilmStock.coast, .valley, .clear] {
            let y = LUT.transform(sky, stock)
            XCTAssertGreaterThan(y.z - y.x, 0.05, "\(stock.id) sky lost its blue: \(y)")
        }
    }

    func testCacheKeyTracksParameters() {
        let a = LUT.cacheKey(.honey, expandSDR: false)
        XCTAssertEqual(a, LUT.cacheKey(.honey, expandSDR: false))
        XCTAssertNotEqual(a, LUT.cacheKey(.honey, expandSDR: true))
        XCTAssertNotEqual(a, LUT.cacheKey(FilmStock.honey.with(\.saturation, 0.5), expandSDR: false))
    }

    func testToneMonochromeIsWarm() {
        let y = LUT.transform(RGB(repeating: 0.05), .umber)
        XCTAssertGreaterThan(y.x, y.z, "Umber shadows should be warm")
        XCTAssertEqual(Set(FilmStock.all.map(\.id)).count, FilmStock.all.count, "stock ids are unique")
    }

    func testStrengthScalesTexture() {
        let s = FilmStock.night.scaled(by: 0)
        XCTAssertEqual(s.halation, 0); XCTAssertEqual(s.aberration, 0)
        XCTAssertGreaterThan(s.grain, 0, "grain is kept at zero strength")
    }
}

final class CropTests: XCTestCase {
    private func image(_ w: CGFloat, _ h: CGFloat) -> CIImage { CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: w, height: h)) }

    func testPortraitThreeTwo() {
        let e = FilmPipeline.crop(image(3024, 4032), to: .r3x2).extent
        XCTAssertEqual(e.width / e.height, 2.0 / 3.0, accuracy: 0.002)
        XCTAssertEqual(e.origin, .zero)
    }

    func testLandscapeSquareAndPano() {
        XCTAssertEqual(FilmPipeline.crop(image(4032, 3024), to: .r1x1).extent.size, CGSize(width: 3024, height: 3024))
        let p = FilmPipeline.crop(image(4032, 3024), to: .pano).extent
        XCTAssertEqual(p.width / p.height, 65.0 / 24.0, accuracy: 0.01)
    }

    /// Sliding moves the frame within the negative, never changes its size, and stops at the edges.
    func testCropShiftSlidesWithinFrame() {
        let e = CGRect(x: 0, y: 0, width: 3024, height: 4032)       // portrait 3:4
        let centred = FilmPipeline.cropRect(e, to: .r1x1)
        let top = FilmPipeline.cropRect(e, to: .r1x1, shift: 1)
        let bottom = FilmPipeline.cropRect(e, to: .r1x1, shift: -1)
        XCTAssertEqual(top.size, centred.size); XCTAssertEqual(bottom.size, centred.size)
        XCTAssertEqual(top.maxY, e.maxY); XCTAssertEqual(bottom.minY, e.minY)
        XCTAssertEqual(FilmPipeline.cropRect(e, to: .r1x1, shift: 5), top, "clamped to the edge")
        XCTAssertEqual(FilmPipeline.slideAxis(width: 3024, height: 4032, aspect: .r1x1), .vertical)
        XCTAssertEqual(FilmPipeline.slideAxis(width: 3024, height: 4032, aspect: .r3x2), .horizontal)
        XCTAssertNil(FilmPipeline.slideAxis(width: 3024, height: 4032, aspect: .r4x3), "no room to slide")
        XCTAssertNil(FilmPipeline.slideAxis(width: 3024, height: 4032, aspect: nil))
    }

    func testFullFrameKeepsEverything() {
        XCTAssertEqual(FilmPipeline.crop(image(4032, 3024), to: nil).extent.size, CGSize(width: 4032, height: 3024))
    }
}

final class RecipeTests: XCTestCase {
    /// A recipe written by the first version with negatives: none of the later keys.
    func testOldRecipeStillDecodes() throws {
        let json = #"{"exposure":0,"aspect":"3:2","grainAmount":1,"halation":true,"flare":false,"dateStamp":true,"frame":"white","date":800000000,"sceneReferred":true}"#
        let r = try JSONDecoder().decode(DevelopOptions.self, from: Data(json.utf8))
        XCTAssertEqual(r.aspect, .r3x2)
        XCTAssertEqual(r.flareStrength, 0)
        XCTAssertNil(r.pushPull); XCTAssertNil(r.strength); XCTAssertNil(r.negativeFormat)
        XCTAssertEqual(r.frame, .white)
    }

    func testRoundTrip() throws {
        var o = DevelopOptions(); o.pushPull = -0.7; o.strength = 0.4; o.aspect = nil; o.negativeFormat = 2
        let back = try JSONDecoder().decode(DevelopOptions.self, from: JSONEncoder().encode(o))
        XCTAssertEqual(back.pushPull, -0.7); XCTAssertEqual(back.strength, 0.4); XCTAssertNil(back.aspect)
        XCTAssertEqual(back.negativeFormat, 2)
    }

    @MainActor
    func testCaptureDateFromExif() {
        let meta: [String: Any] = [kCGImagePropertyExifDictionary as String: [
            kCGImagePropertyExifDateTimeOriginal as String: "2025:10:31 18:45:12",
            kCGImagePropertyExifOffsetTimeOriginal as String: "-05:00",
        ]]
        let d = AppModel.captureDate(meta)
        XCTAssertEqual(d?.timeIntervalSince1970, 1761954312)
        XCTAssertNil(AppModel.captureDate([:]))
    }
}

final class NegativeCodecTests: XCTestCase {
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let p3 = CGColorSpace(name: CGColorSpace.displayP3)!

    private func value(of image: CIImage) -> Float {
        var px = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return px[1]
    }

    /// Encode → 10-bit HEIF → decode keeps scene values from deep shadow to bright highlight.
    func testRoundTripThroughHEIF() throws {
        for v in [0.0028, 0.02, 0.18, 1.0, 6.0] {
            let scene = CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!)
                .cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
            let heif = try context.heif10Representation(of: NegativeCodec.encode(scene), colorSpace: p3, options: [:])
            let back = NegativeCodec.decode(try XCTUnwrap(CIImage(data: heif)), format: NegativeCodec.current)
            let got = Double(value(of: back))
            XCTAssertEqual(got, v, accuracy: v * 0.04 + 0.0003, "value \(v) came back as \(got)")
        }
    }

    func testLegacyNegativesStillDecode() {
        let stored = CIImage(color: CIColor(red: 0.0225, green: 0.0225, blue: 0.0225, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(Double(value(of: NegativeCodec.decode(stored, format: nil))), 0.18, accuracy: 0.002)
    }
}

final class RollArchiveTests: XCTestCase {
    func testExportImportRoundTrip() throws {
        let fm = FileManager.default
        let src = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dst = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: src, withIntermediateDirectories: true)
        let files = ["1_honey.jpg": Data(repeating: 7, count: 5000), "1.neg.heic": Data(repeating: 3, count: 12000),
                     "1.recipe.json": Data("{}".utf8), "empty.photos": Data()]
        for (n, d) in files { try d.write(to: src.appendingPathComponent(n)) }

        let stocks = Data(#"[{"id":"custom-x"}]"#.utf8)
        let archive = try RollArchive.export(from: src, stocks: stocks)
        let first = try RollArchive.importArchive(archive, into: dst)
        XCTAssertEqual(first.added, files.count - 1, "Photos links stay behind")
        XCTAssertEqual(first.stocks, stocks)
        for (n, d) in files where !n.hasSuffix(".photos") { XCTAssertEqual(try Data(contentsOf: dst.appendingPathComponent(n)), d, n) }
        XCTAssertFalse(fm.fileExists(atPath: dst.appendingPathComponent("empty.photos").path))
        XCTAssertEqual(try RollArchive.importArchive(archive, into: dst).added, 0, "existing files are kept, not duplicated")
    }

    func testRejectsNonArchive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data("hello".utf8).write(to: url)
        XCTAssertThrowsError(try RollArchive.importArchive(url, into: FileManager.default.temporaryDirectory))
    }

    /// A crafted archive can't write outside the roll folder.
    func testIgnoresPathTraversal() throws {
        var data = Data("LATROLL1".utf8)
        let name = Data("../evil.txt".utf8)
        data += withUnsafeBytes(of: UInt32(name.count).littleEndian) { Data($0) } + name
        data += withUnsafeBytes(of: UInt64(3).littleEndian) { Data($0) } + Data("bad".utf8)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: url)
        let dst = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertEqual(try RollArchive.importArchive(url, into: dst).added, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dst.deletingLastPathComponent().appendingPathComponent("evil.txt").path))
    }
}

extension NegativeCodecTests {
    /// Same check without the HEIF step, to tell encoding problems from file-format problems.
    func testCodecMathKeepsHighlights() {
        let scene = CIImage(color: CIColor(red: 6, green: 6, blue: 6, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        XCTAssertEqual(Double(value(of: scene)), 6, accuracy: 0.01, "test input itself")
        let back = NegativeCodec.decode(NegativeCodec.encode(scene), format: NegativeCodec.current)
        XCTAssertEqual(Double(value(of: back)), 6, accuracy: 0.05)
    }
}

final class EdgeTests: XCTestCase {
    func testWholePixelsRoundsInward() {
        let r = FilmPipeline.wholePixels(CGRect(x: 0.3, y: 0, width: 4033.7, height: 2688.6))
        XCTAssertEqual(r, CGRect(x: 1, y: 0, width: 4033, height: 2688))
        XCTAssertEqual(FilmPipeline.wholePixels(CGRect(x: 0, y: 0, width: 4032, height: 3024)), CGRect(x: 0, y: 0, width: 4032, height: 3024))
    }

    /// The framed print's outer edges are paper, not a dark unpainted column/row.
    func testFramedPrintHasNoDarkEdge() throws {
        for (w, h) in [(3023, 4031), (4033, 2689), (1001, 667)] {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            var o = DevelopOptions(); o.frame = .white
            let out = Finisher.finish(ctx.makeImage()!, stock: .honey, options: o)
            let ow = out.width, oh = out.height
            var px = [UInt8](repeating: 0, count: ow * oh * 4)
            let read = CGContext(data: &px, width: ow, height: oh, bitsPerComponent: 8, bytesPerRow: ow * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            read.draw(out, in: CGRect(x: 0, y: 0, width: ow, height: oh))
            for (x, y, edge) in [(ow - 1, oh / 2, "right"), (0, oh / 2, "left"), (ow / 2, 0, "top"), (ow / 2, oh - 1, "bottom")] {
                XCTAssertGreaterThan(px[(y * ow + x) * 4], 230, "\(w)x\(h): \(edge) edge isn't paper")
            }
        }
    }
}

final class ScanCharacterTests: XCTestCase {
    func testSeededRandomIsDeterministic() {
        var a = SeededRandom(seed: 42), b = SeededRandom(seed: 42), c = SeededRandom(seed: 43)
        let xs = (0..<5).map { _ in a.unit() }
        XCTAssertEqual(xs, (0..<5).map { _ in b.unit() })
        XCTAssertNotEqual(xs, (0..<5).map { _ in c.unit() })
        XCTAssert(xs.allSatisfy { (0..<1).contains($0) })
    }

    /// 35mm border: sprocket bands go on the long sides, and edges are whole pixels with no unpainted sliver.
    func testFilmBorderLayout() {
        for (w, h) in [(4032, 2688), (2688, 4032)] {
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(gray: 0.5, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            var o = DevelopOptions(); o.frame = .film; o.dust = true
            let out = Finisher.finish(ctx.makeImage()!, stock: .reel, options: o)
            let addedW = out.width - w, addedH = out.height - h
            if w > h { XCTAssertGreaterThan(addedH, addedW, "landscape: rebate top/bottom") }
            else { XCTAssertGreaterThan(addedW, addedH, "portrait: rebate left/right") }
        }
    }

    func testOldRecipesDecodeWithoutScanFields() throws {
        let json = #"{"exposure":0,"aspect":"3:2","grainAmount":1,"halation":true,"flare":true,"dateStamp":false,"frame":"none","date":800000000,"sceneReferred":true}"#
        let r = try JSONDecoder().decode(DevelopOptions.self, from: Data(json.utf8))
        XCTAssertNil(r.lightLeak); XCTAssertNil(r.dust)
        XCTAssertEqual(try JSONDecoder().decode(DevelopOptions.self, from: Data(#"{"frame":"film","date":1,"exposure":0,"grainAmount":1,"halation":true,"flare":true,"dateStamp":false,"sceneReferred":false}"#.utf8)).frame, .film)
    }
}

final class CustomStockTests: XCTestCase {
    func testNeutralCustomStockMatchesBase() {
        var c = CustomStock(); c.baseID = "coast"
        let s = c.stock, base = FilmStock.coast
        XCTAssertEqual(s.contrast, base.contrast); XCTAssertEqual(s.saturation, base.saturation)
        XCTAssertEqual(s.black, base.black); XCTAssertEqual(s.grain, base.grain)
        XCTAssertEqual(s.id, c.id); XCTAssertNotEqual(LUT.cacheKey(s, expandSDR: false), LUT.cacheKey(base, expandSDR: false))
    }

    func testAdjustmentsMoveTheRightWay() {
        var c = CustomStock(); c.baseID = "clear"
        c.warmth = 1; c.fade = 1; c.saturation = -1; c.grain = 2
        let s = c.stock, base = FilmStock.clear
        XCTAssertGreaterThan(s.temperature, base.temperature)
        XCTAssertGreaterThan(s.black.x, base.black.x)
        XCTAssertLessThan(s.saturation, base.saturation)
        XCTAssertEqual(s.grain, base.grain * 2, accuracy: 1e-9)
        let warm = LUT.transform(RGB(repeating: 0.18), s)
        XCTAssertGreaterThan(warm.x, warm.z, "warmer stock prints grey warm")
    }

    func testRegistryResolvesCustomIDs() throws {
        let c = CustomStock()
        StockRegistry.set([c])
        defer { StockRegistry.set([]) }
        XCTAssertEqual(FilmStock.with(id: c.id)?.name, c.name)
        XCTAssert(FilmStock.available.contains { $0.id == c.id })
        let round = try JSONDecoder().decode([CustomStock].self, from: JSONEncoder().encode([c]))
        XCTAssertEqual(round, [c])
    }
}

final class PortraitTests: XCTestCase {
    private let ctx = CIContext(options: [.cacheIntermediates: false])

    private func value(_ image: CIImage, at p: CGPoint) -> Float {
        var px = [Float](repeating: 0, count: 4)
        ctx.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: p.x, y: p.y, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return px[0]
    }

    /// Mask is clear where depth matches focus and full where it's far from it.
    func testBlurMaskFollowsFocus() throws {
        let e = CGRect(x: 0, y: 0, width: 400, height: 400)
        // Left half near (1), right half far (0).
        let near = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 400))
        let depth = near.composited(over: CIImage(color: .black).cropped(to: e))
        let mask = try XCTUnwrap(Portrait.blurMask(depth, focus: 1, extent: e, short: 400))
        XCTAssertLessThan(value(mask, at: CGPoint(x: 40, y: 200)), 0.05, "in-focus side stays sharp")
        XCTAssertGreaterThan(value(mask, at: CGPoint(x: 360, y: 200)), 0.95, "far side is fully blurred")
    }

    /// The sharp subject must not smear into the blurred background beside it.
    func testBackgroundBlurDoesNotBleedSubject() throws {
        let e = CGRect(x: 0, y: 0, width: 400, height: 200)
        let lin = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0, alpha: 1, colorSpace: lin)!).cropped(to: CGRect(x: 0, y: 0, width: 200, height: 200))
        let img = red.composited(over: CIImage(color: CIColor(red: 0, green: 0, blue: 1, alpha: 1, colorSpace: lin)!).cropped(to: e))
        let bg = CIImage(color: .white).cropped(to: CGRect(x: 200, y: 0, width: 200, height: 200))
        let weight = bg.composited(over: CIImage(color: .black).cropped(to: e))   // 1 = background (right half)
        let out = try XCTUnwrap(Portrait.backgroundBlur(img, weight: weight, extent: e) { $0.applyingGaussianBlur(sigma: 20) })
        let plain = img.clampedToExtent().applyingGaussianBlur(sigma: 20)
        let p = CGPoint(x: 212, y: 100)
        XCTAssertLessThan(value(out, at: p), 0.03, "no red from the subject in the background blur")
        XCTAssertGreaterThan(value(plain, at: p), 0.2, "a plain blur does bleed (sanity check)")
    }

    func testRecipeCarriesPortraitFields() throws {
        var o = DevelopOptions(); o.portraitLens = .swirl; o.blurAmount = 0.4; o.focusDepth = 0.7
        let back = try JSONDecoder().decode(DevelopOptions.self, from: JSONEncoder().encode(o))
        XCTAssertEqual(back.portraitLens, .swirl); XCTAssertEqual(back.blurAmount, 0.4); XCTAssertEqual(back.focusDepth, 0.7)
    }
}

final class StockCodeTests: XCTestCase {
    func testRoundTripAndPasteFromMessage() throws {
        var c = CustomStock(); c.name = "Beach"; c.baseID = "coast"; c.warmth = 0.4; c.grain = 1.6
        let code = try XCTUnwrap(StockCode.encode(c))
        XCTAssert(code.hasPrefix("LTN1-")); XCTAssertLessThan(code.count, 400)
        let back = try XCTUnwrap(StockCode.decode("Try my stock! \(code) 🎞"))
        XCTAssertEqual(back.name, "Beach"); XCTAssertEqual(back.baseID, "coast"); XCTAssertEqual(back.warmth, 0.4)
        XCTAssertNotEqual(back.id, c.id, "imports get a fresh id")
    }

    func testRejectsGarbage() {
        XCTAssertNil(StockCode.decode("hello"))
        XCTAssertNil(StockCode.decode("LTN1-notbase64!!"))
    }
}

final class DoubleExposureTests: XCTestCase {
    private let ctx = CIContext(options: [.cacheIntermediates: false])
    private let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!

    private func grey(_ v: Double, _ w: CGFloat, _ h: CGFloat) -> CIImage {
        CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: linear)!).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
    }

    private func value(_ image: CIImage, at p: CGPoint) -> Float {
        var px = [Float](repeating: 0, count: 4)
        ctx.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: p.x, y: p.y, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
        return px[1]
    }

    /// Two mid-grey exposures add up to one mid-grey exposure, on the first frame's canvas.
    func testTwoExposuresAddToOne() {
        let out = Darkroom.superimpose(grey(0.18, 300, 200), grey(0.18, 200, 300))
        XCTAssertEqual(out.extent, CGRect(x: 0, y: 0, width: 300, height: 200))
        for p in [CGPoint(x: 1, y: 1), CGPoint(x: 150, y: 100), CGPoint(x: 298, y: 198)] {
            XCTAssertEqual(value(out, at: p), 0.18, accuracy: 0.003)
        }
    }

    /// A bright second exposure shows through over a dark first one.
    func testSecondFrameShowsThrough() {
        let out = Darkroom.superimpose(grey(0, 100, 100), grey(0.5, 100, 100))
        XCTAssertEqual(value(out, at: CGPoint(x: 50, y: 50)), 0.25, accuracy: 0.003)
    }
}

final class ContactSheetTests: XCTestCase {
    private func frame(_ w: Int, _ h: Int, _ n: Int) -> ContactSheet.Frame {
        let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 0.5, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return .init(image: c.makeImage()!, number: n, stock: "Honey 200")
    }

    func testStripsOfSix() throws {
        let one = try XCTUnwrap(ContactSheet.render([frame(30, 20, 1)], title: "T", seed: 1))
        let seven = try XCTUnwrap(ContactSheet.render((1...7).map { frame($0 % 2 == 0 ? 20 : 30, $0 % 2 == 0 ? 30 : 20, $0) }, title: "T", seed: 1))
        XCTAssertEqual(one.width, seven.width, "strips are always six frames wide")
        XCTAssertGreaterThan(seven.height, one.height, "a seventh frame starts a second strip")
        XCTAssertGreaterThan(one.width, one.height)
    }

    func testEmptyRollHasNoSheet() {
        XCTAssertNil(ContactSheet.render([], title: "T", seed: 1))
    }
}

final class ContactFrameTests: XCTestCase {
    /// The sheet shows the whole 3:2 negative; a square crop of a 4:3 frame is marked as the middle three-quarters.
    func testCropMarkSitsInsideTheFullFrame() async throws {
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let scene = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: linear)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 400, height: 300))
        let heif = try XCTUnwrap(CIContext().heif10Representation(of: NegativeCodec.encode(scene),
                                                                    colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, options: [:]))
        var recipe = DevelopOptions(); recipe.negativeFormat = NegativeCodec.current
        recipe.aspect = .r1x1; recipe.grainAmount = 0
        let (image, mark) = try await Darkroom.shared.contactFrame(negative: heif, recipe: recipe, stock: .honey, maxPixel: 400)
        XCTAssertEqual(Double(image.width) / Double(image.height), 1.5, accuracy: 0.02)
        let m = try XCTUnwrap(mark)
        XCTAssertEqual(m.width, 0.75, accuracy: 0.01); XCTAssertEqual(m.minX, 0.125, accuracy: 0.01)

        recipe.aspect = .r3x2
        let (_, none) = try await Darkroom.shared.contactFrame(negative: heif, recipe: recipe, stock: .honey, maxPixel: 400)
        XCTAssertNil(none, "a 3:2 frame needs no mark")
    }
}

extension DoubleExposureTests {
    /// Balance moves the light from the base to the frame on top.
    func testBalanceSharesTheLight() {
        let base = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 100, height: 100))
        let ctx = CIContext(options: [.cacheIntermediates: false])
        func v(_ i: CIImage) -> Float {
            var px = [Float](repeating: 0, count: 4)
            ctx.render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 50, y: 50, width: 1, height: 1), format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)
            return px[1]
        }
        XCTAssertEqual(v(Darkroom.superimpose(base, black, balance: 0.25)), 0.375, accuracy: 0.003)
        XCTAssertEqual(v(Darkroom.superimpose(base, black, balance: 0.75)), 0.125, accuracy: 0.003)
    }
}

final class RollTrashTests: XCTestCase {
    func testTrashRestoreAndPurge() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let rollDir = root.appendingPathComponent("Roll")
        try FileManager.default.createDirectory(at: rollDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let base = "1795000000000"
        for name in ["\(base)_honey.jpg", "\(base).neg.heic", "\(base).recipe.json"] { try Data([1]).write(to: rollDir.appendingPathComponent(name)) }
        try "ASSET-1".write(to: rollDir.appendingPathComponent("\(base).photos"), atomically: true, encoding: .utf8)

        let roll = RollStore(folder: rollDir)
        let item = try XCTUnwrap(roll.items.first)
        roll.trash(item)
        XCTAssertTrue(roll.items.isEmpty)
        XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: rollDir.path)).isEmpty, "every file moves out")
        XCTAssertEqual(roll.trashedPhotoLinks().first?.photosID, "ASSET-1")

        roll.restore(base: base)
        XCTAssertEqual(roll.items.map(\.base), [base])
        XCTAssertTrue(roll.items[0].hasNegative)
        XCTAssertTrue(roll.trashedPhotoLinks().isEmpty)

        roll.trash(roll.items[0])
        roll.purgeTrash(olderThan: 30)
        XCTAssertEqual(roll.trashedPhotoLinks().count, 1, "recent trash is kept")
        let marker = root.appendingPathComponent("RollTrash/\(base).trashed")
        try ISO8601DateFormatter().string(from: Date().addingTimeInterval(-40 * 86_400)).write(to: marker, atomically: true, encoding: .utf8)
        roll.purgeTrash(olderThan: 30)
        XCTAssertTrue(roll.trashedPhotoLinks().isEmpty)
        XCTAssertTrue((try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("RollTrash").path)).isEmpty)
    }
}

final class FlareTests: XCTestCase {
    /// In a RAW, only sun-level sources throw ghosts: a bright patch (sky through branches, sunlit bark) doesn't.
    func testOnlyTheSunThrowsGhosts() {
        func peak(forLuma l: Double) -> Float { Float(l / 2.5 - 1) }   // the hot-spot mask's scale for RAW
        XCTAssertEqual(FilmPipeline.flareIntensity(peak: peak(forLuma: 5), sceneReferred: true), 0)
        XCTAssertEqual(FilmPipeline.flareIntensity(peak: 6, sceneReferred: true), 1, accuracy: 1e-9)   // clipped sun
        let mid = FilmPipeline.flareIntensity(peak: peak(forLuma: 12.5), sceneReferred: true)
        XCTAssertGreaterThan(mid, 0); XCTAssertLessThan(mid, 1)
        XCTAssertEqual(FilmPipeline.flareIntensity(peak: 0.03, sceneReferred: false), 1, accuracy: 1e-6)
    }

    /// Night is tungsten-balanced: mid grey prints neutral-to-cool, not warm.
    func testNightIsNotWarmOverall() {
        let o = LUT.transform(RGB(0.18, 0.18, 0.18), FilmStock.night.forRAW())
        XCTAssertLessThanOrEqual(o.x, o.z + 0.005)
    }
}

final class LongExposureTests: XCTestCase {
    private let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private func flat(_ v: Double) -> CIImage {
        CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: linear)!).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
    }
    private func value(_ i: CIImage) -> Float {
        var px = [Float](repeating: 0, count: 4)
        CIContext().render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 4, y: 4, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
        return px[1]
    }

    /// A running sum as the stacker builds it: colour and coverage (alpha) both add up.
    private func stacked(_ values: [Double]) -> CIImage {
        values.map(flat).reduce(nil as CIImage?) { acc, f in
            acc.map { f.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? f
        }!
    }

    /// Four frames of a dim wall average to the wall; a headlight that passed once survives as a trail.
    func testTrailsKeepPassingLights() {
        let wallSum = stacked([0.1, 0.1, 0.1, 0.1]), wallMax = flat(0.12)
        XCTAssertEqual(value(LongExposure.blend(sum: wallSum, max: wallMax, count: 4, trails: true)), 0.1, accuracy: 0.003)
        let lightSum = stacked([0.1, 0.1, 0.1, 1.0]), lightMax = flat(1.0)  // a headlight passed once
        XCTAssertEqual(value(LongExposure.blend(sum: lightSum, max: lightMax, count: 4, trails: true)), 1.0, accuracy: 0.01)
        XCTAssertEqual(value(LongExposure.blend(sum: lightSum, max: lightMax, count: 4, trails: false)), 0.325, accuracy: 0.003)
    }

    /// Where only some frames reached (the edges of a handheld stack), the average is over those frames only, not
    /// darkened by the ones that missed.
    func testEdgesAverageOnlyTheFramesThatReached() {
        let clear = CIImage(color: .clear).cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        let sum = [flat(0.3), flat(0.3), clear, clear].reduce(nil as CIImage?) { acc, f in
            acc.map { f.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? f
        }!
        XCTAssertEqual(value(LongExposure.blend(sum: sum, max: flat(0.3), count: 4, trails: false)), 0.3, accuracy: 0.003)
    }

    /// A frame the hand moved is put back where the first frame was.
    func testAlignerUndoesHandShake() {
        let size = CGRect(x: 0, y: 0, width: 1024, height: 768)
        // Something with detail to lock onto: a few bright blocks over blurred noise.
        var scene = CIFilter(name: "CIRandomGenerator")!.outputImage!.applyingGaussianBlur(sigma: 3)
            .applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 25])
            .applyingFilter("CIColorClamp")
        for (i, r) in [CGRect(x: 120, y: 90, width: 160, height: 120), CGRect(x: 600, y: 420, width: 220, height: 90),
                       CGRect(x: 380, y: 200, width: 60, height: 260)].enumerated() {
            scene = CIImage(color: CIColor(red: 1, green: Double(i) / 3, blue: 0.2)).cropped(to: r).composited(over: scene)
        }
        // The camera sees a full frame each time; the hand moved it 17 px right and 11 px down.
        let moved = scene.transformed(by: CGAffineTransform(translationX: 17, y: -11)).cropped(to: size)
        scene = scene.cropped(to: size)
        let aligner = FrameAligner()
        _ = aligner.align(scene)
        let back = aligner.align(moved)
        XCTAssertEqual(aligner.failures, 0)
        XCTAssertEqual(aligner.last.tx, -17, accuracy: 1.5); XCTAssertEqual(aligner.last.ty, 11, accuracy: 1.5)
        // Compare the middle of the frame (the edges of the moved frame are empty).
        let probe = CGRect(x: 200, y: 150, width: 600, height: 450)
        func diff(_ a: CIImage, _ b: CIImage) -> Float {
            let d = a.applyingFilter("CIColorAbsoluteDifference", parameters: ["inputImage2": b])
                .applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: probe)])
            var px = [Float](repeating: 0, count: 4)
            CIContext().render(d, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
            return (px[0] + px[1] + px[2]) / 3
        }
        let before = diff(moved, scene), after = diff(back, scene)
        XCTAssertLessThan(after, before * 0.35, "before \(before), after \(after)")
    }

    func testShutterLabels() {
        XCTAssertEqual(LongExposure.label(0), "AUTO")
        XCTAssertEqual(LongExposure.label(1.0 / 15), "1/15")
        XCTAssertEqual(LongExposure.label(8), "8\"")
    }
}

final class LabLookTests: XCTestCase {
    private func value(_ i: CIImage) -> RGB {
        var px = [Float](repeating: 0, count: 4)
        CIContext().render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 2, y: 2, width: 1, height: 1), format: .RGBAf,
                           colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        return RGB(Double(px[0]), Double(px[1]), Double(px[2]))
    }
    private func patch(_ v: Double) -> CIImage {
        CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
    }

    /// Expired film lifts the blacks and pulls the whites down: less contrast.
    func testExpiredFogsAndFades() {
        let black = value(FilmPipeline.expire(patch(0.02), amount: 1, seed: 7)), white = value(FilmPipeline.expire(patch(0.95), amount: 1, seed: 7))
        XCTAssertGreaterThan(black.sum() / 3, 0.08)
        XCTAssertLessThan(white.sum() / 3, 0.9)
        let none = value(FilmPipeline.expire(patch(0.5), amount: 0, seed: 7))
        XCTAssertEqual(none.sum() / 3, 0.5, accuracy: 0.01)
    }

    /// Frontier scans are punchier than Noritsu's.
    func testFrontierHasMoreContrastThanNoritsu() {
        func spread(_ s: ScannerLook) -> Double { value(FilmPipeline.scan(patch(0.85), s)).sum() - value(FilmPipeline.scan(patch(0.15), s)).sum() }
        XCTAssertGreaterThan(spread(.frontier), spread(.noritsu))
    }
}

final class RollDayTests: XCTestCase {
    func testGroupsByDayNewestFirst() {
        let cal = Calendar.current
        let d1 = cal.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 18))!
        let d2 = cal.date(from: DateComponents(year: 2026, month: 11, day: 21, hour: 9))!
        let d3 = cal.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 17))!
        let folder = URL(fileURLWithPath: "/tmp")
        let items = [d1, d2, d3].map { RollItem(base: String(Int64($0.timeIntervalSince1970 * 1000)), stockID: "honey", date: $0, folder: folder) }
        let days = RollDay.group(items)
        XCTAssertEqual(days.map(\.key), ["2026-11-21", "2026-11-20"])
        XCTAssertEqual(days[0].items.count, 2)
        XCTAssertEqual(days[1].title, "FRI 20 NOV")
    }
}

final class SocialPrintTests: XCTestCase {
    func testPostAndStorySizes() throws {
        let c = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        c.setFillColor(gray: 0.4, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        let print = c.makeImage()!
        for f in SocialPrint.Format.allCases {
            let data = try XCTUnwrap(SocialPrint.render(print, format: f, border: .none, stock: "Honey 200"))
            let img = try XCTUnwrap(UIImage(data: data))
            XCTAssertEqual(img.size.width * img.scale, f.size.width)
            XCTAssertEqual(img.size.height * img.scale, f.size.height)
        }
    }
}

final class MeterTests: XCTestCase {
    /// A paused camera reports NaN exposure: the meter shows a dash instead of crashing.
    func testMeterSurvivesInvalidReadings() {
        XCTAssertEqual(MatchNeedle.shutter(.nan), "—")
        XCTAssertEqual(MatchNeedle.shutter(.infinity), "—")
        XCTAssertEqual(MatchNeedle.shutter(0), "—")
        XCTAssertEqual(MatchNeedle.shutter(1.0 / 125), "1/125")
        XCTAssertEqual(MatchNeedle.shutter(2), "2\"")
    }
}

final class PanoramaTests: XCTestCase {
    private let linear = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private func pixel(_ i: CIImage, _ p: CGPoint) -> SIMD3<Float> {
        var px = [Float](repeating: 0, count: 4)
        CIContext().render(i, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: p.x, y: p.y, width: 1, height: 1), format: .RGBAf, colorSpace: linear)
        return SIMD3(px[0], px[1], px[2])
    }

    /// Three overlapping strips of one scene stitch back into (most of) the scene, in the right place.
    func testStripsStitchBackTogether() throws {
        let scene = SimulatedScene.capture
        let e = scene.extent
        let w = (e.width * 0.5).rounded(), step = (e.width * 0.25).rounded()
        let strips = (0..<3).map { i in
            scene.cropped(to: CGRect(x: e.minX + CGFloat(i) * step, y: e.minY, width: w, height: e.height))
        }
        let pano = try Panorama.stitch(strips, focal35: nil)
        // Width close to the original (allowing for the clean-edge crop), height kept.
        XCTAssertGreaterThan(pano.extent.width, e.width * 0.9)
        XCTAssertLessThanOrEqual(pano.extent.width, e.width + 2)
        XCTAssertGreaterThan(pano.extent.height, e.height * 0.95)
        // Points right across the panorama, including both overlaps, match the scene and are fully opaque.
        let dx = e.width - pano.extent.width, dy = e.height - pano.extent.height
        for fx in [0.15, 0.3, 0.38, 0.5, 0.62, 0.7, 0.85] {
            for fy in [0.3, 0.6] {
                let p = CGPoint(x: (pano.extent.width * fx).rounded(), y: (pano.extent.height * fy).rounded())
                let original = pixel(scene, CGPoint(x: e.minX + p.x + dx / 2, y: e.minY + p.y + dy / 2))
                XCTAssertLessThan(simd_length(pixel(pano, p) - original), 0.08, "at \(fx), \(fy)")
            }
        }
        var px = [Float](repeating: 0, count: 4)
        CIContext().render(pano, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: (pano.extent.width * 0.38).rounded(), y: 100, width: 1, height: 1),
                           format: .RGBAf, colorSpace: linear)
        XCTAssertEqual(px[3], 1, accuracy: 0.001, "overlaps stay opaque")
    }

    /// Something in one shot's overlap but not the other's (a passer-by, or a close object shifted by parallax)
    /// comes out whole or not at all — never as a see-through double.
    func testSeamAvoidsGhosts() throws {
        let scene = SimulatedScene.capture
        let e = scene.extent
        let w = (e.width * 0.5).rounded(), step = (e.width * 0.25).rounded()
        let a = scene.cropped(to: CGRect(x: e.minX, y: e.minY, width: w, height: e.height))
        let bar = CGRect(x: e.minX + e.width * 0.28, y: e.minY + e.height * 0.2, width: e.width * 0.03, height: e.height * 0.6)
        let b = CIImage(color: .black).cropped(to: bar).composited(over: scene)
            .cropped(to: CGRect(x: e.minX + step, y: e.minY, width: w, height: e.height))
        let pano = try Panorama.stitch([a, b], focal35: nil)
        let dx = e.width * 0.75 - pano.extent.width, dy = e.height - pano.extent.height
        let p = CGPoint(x: (bar.midX - e.minX - dx / 2).rounded(), y: (bar.midY - e.minY - dy / 2).rounded())
        let got = pixel(pano, p), original = pixel(scene, CGPoint(x: bar.midX, y: bar.midY))
        let ratio = (got.x + got.y + got.z) / max(0.001, original.x + original.y + original.z)
        XCTAssertTrue(ratio < 0.1 || ratio > 0.9, "the object is either there or not, never half (ratio \(ratio))")
    }

    func testRejectsUnrelatedFrames() {
        let a = SimulatedScene.capture
        let b = CIImage(color: .gray).cropped(to: a.extent)
        XCTAssertThrowsError(try Panorama.stitch([a, b], focal35: nil))
    }
}

final class AdaptiveGrainTests: XCTestCase {
    /// Standard deviation of a flat patch after grain, measured in display (sRGB) values.
    private func grainStd(at v: Double, iso: Double? = nil, push: Double = 0) -> Double {
        let lin = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let e = CGRect(x: 0, y: 0, width: 512, height: 512)
        // v is the display value; the pipeline works in linear light.
        let l = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        let flat = CIImage(color: CIColor(red: l, green: l, blue: l, alpha: 1, colorSpace: lin)!).cropped(to: e)
        let out = FilmPipeline.grain(on: flat, stock: .honey, user: 1, push: push, iso: iso, extent: e, short: 512)
        var px = [Float](repeating: 0, count: 256 * 256 * 4)
        CIContext().render(out, toBitmap: &px, rowBytes: 256 * 16, bounds: CGRect(x: 128, y: 128, width: 256, height: 256),
                           format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let g = stride(from: 1, to: px.count, by: 4).map { Double(px[$0]) }
        let mean = g.reduce(0, +) / Double(g.count)
        return (g.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(g.count)).squareRoot()
    }

    func testGrainIsStrongestInTheMidtones() {
        let shadow = grainStd(at: 0.03), mid = grainStd(at: 0.45), highlight = grainStd(at: 0.97)
        XCTAssertGreaterThan(mid, shadow * 1.8)
        XCTAssertGreaterThan(mid, highlight * 2)
    }

    func testHighISOAndPushChangeTheGrain() {
        XCTAssertEqual(FilmPipeline.grainLightFactor(iso: 100), 1)
        XCTAssertLessThan(FilmPipeline.grainLightFactor(iso: 3200), 0.65)
        XCTAssertLessThan(grainStd(at: 0.45, iso: 3200), grainStd(at: 0.45, iso: 100))
        XCTAssertGreaterThan(grainStd(at: 0.45, push: 1), grainStd(at: 0.45))
    }
}

final class DetailTests: XCTestCase {
    private func detail(_ jpeg: Data) -> Double {
        let img = CIImage(data: jpeg)!
        let e = img.extent, c = CGRect(x: e.midX - 500, y: e.midY - 500, width: 1000, height: 1000)
        let hp = img.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: img.clampedToExtent().applyingGaussianBlur(sigma: 1.5)])
        var px = [Float](repeating: 0, count: 4)
        CIContext().render(hp.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: c)]), toBitmap: &px, rowBytes: 16,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        return Double(px[0] + px[1] + px[2])
    }

    /// CRISP keeps more fine detail than VINTAGE; the negative round trip keeps nearly all of it.
    func testCrispIsSharperAndNegativesKeepDetail() async throws {
        var o = DevelopOptions(); o.aspect = .r3x2; o.grainAmount = 0; o.flareAmount = 0; o.halation = false
        o.date = Date(timeIntervalSince1970: 1_800_000_000)
        let frame = CapturedFrame(source: .image(SimulatedScene.capture, sceneReferred: false), metadata: [:])
        let vintage = try await Darkroom.shared.develop(frame, stock: .honey, options: o)
        var c = o; c.crisp = true
        let crisp = try await Darkroom.shared.develop(frame, stock: .honey, options: c)
        XCTAssertGreaterThan(detail(crisp.jpeg), detail(vintage.jpeg) * 1.05)
        let again = try await Darkroom.shared.redevelop(negative: vintage.negative, metadata: [:], stock: .honey, options: vintage.options)
        XCTAssertGreaterThan(detail(again), detail(vintage.jpeg) * 0.97)
    }
}


final class PhotosSyncPlanTests: XCTestCase {
    /// Only photos the library reports as deleted take their frames off the roll — a link that simply doesn't
    /// resolve (another phone, a restored backup, an imported roll) is left alone.
    func testOnlyReportedDeletionsTrash() {
        let linked = [(base: "1", photosID: "A"), (base: "2", photosID: "B"), (base: "3", photosID: "C")]
        let plan = PhotosSync.plan(linked: linked, deleted: ["B"], trashed: [], present: [])
        XCTAssertEqual(plan.trash, ["2"])
        let migrated = PhotosSync.plan(linked: linked, deleted: [], trashed: [], present: [])
        XCTAssertTrue(migrated.trash.isEmpty, "nothing reported deleted: nothing trashed, even if no link resolves")
    }

    func testRestoresWhenThePhotoComesBack() {
        let trashed = [(base: "9", photosID: "Z"), (base: "8", photosID: "Y")]
        let plan = PhotosSync.plan(linked: [], deleted: [], trashed: trashed, present: ["Z"])
        XCTAssertEqual(plan.restore, ["9"])
    }
}

final class StockSnapshotTests: XCTestCase {
    func testFramesKeepTheirOwnCopyOfACustomStock() throws {
        var mine = CustomStock(); mine.id = "custom-snaptest"; mine.baseID = "coast"; mine.warmth = 0.5
        var recipe = DevelopOptions(); recipe.customStock = mine
        // The stock is no longer installed (deleted): the frame's own copy is used.
        let resolved = try XCTUnwrap(DevelopOptions.resolveStock(stockID: "custom-snaptest", recipe: recipe))
        XCTAssertEqual(resolved.id, "custom-snaptest")
        XCTAssertEqual(resolved.temperature, mine.stock.temperature)
        // No copy and not installed: reported as missing (never silently swapped for another stock).
        XCTAssertNil(DevelopOptions.resolveStock(stockID: "custom-gone", recipe: DevelopOptions()))
        // Built-in stocks resolve by id.
        XCTAssertEqual(DevelopOptions.resolveStock(stockID: "honey", recipe: DevelopOptions())?.id, "honey")
        // The copy survives the recipe's JSON round trip.
        let back = try JSONDecoder().decode(DevelopOptions.self, from: JSONEncoder().encode(recipe))
        XCTAssertEqual(back.customStock, mine)
    }
}

final class LensRoutingTests: XCTestCase {
    private func pick(_ zoom: CGFloat, hiRes: Bool = false, physical: Bool = false, has48: Bool = true) -> CameraController.LensCamera {
        CameraController.lensCamera(lensZoom: zoom, baseZoom: 2, highResolution: hiRes, mainHas48: has48, needsPhysical: physical,
                                    hasUltraWide: true, hasTele: true)
    }

    func testRoutesToTheRightCamera() {
        XCTAssertEqual(pick(2), .virtual, "plain shooting keeps the smooth combined camera")
        XCTAssertEqual(pick(2, hiRes: true), .main, "48MP at 1× needs the main camera on its own")
        XCTAssertEqual(pick(2, hiRes: true, has48: false), .virtual)
        XCTAssertEqual(pick(6, hiRes: true), .virtual, "48MP only exists at 1×")
        XCTAssertEqual(pick(1, physical: true), .ultraWide, "ZERO / slow shutter at .5×")
        XCTAssertEqual(pick(2, physical: true), .main)
        XCTAssertEqual(pick(6, physical: true), .tele)
        XCTAssertEqual(pick(4, physical: true), .main, "a 2× crop of the main camera stays on it")
    }
}

final class RollStoreFlowTests: XCTestCase {
    func testAddThenRedevelopOnAnotherStock() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let roll = RollStore(folder: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        var o = DevelopOptions(); o.date = Date(timeIntervalSince1970: 1_800_000_000); o.grainAmount = 1.5
        let item = try roll.add(DevelopResult(jpeg: Data([1, 2, 3]), negative: Data([9]), options: o, depth: nil), stock: .honey)
        XCTAssertEqual(roll.items.map(\.id), [item.id])
        XCTAssertTrue(item.hasNegative)
        XCTAssertEqual(roll.recipe(for: item).grainAmount, 1.5)

        // A second frame at the same instant never overwrites the first.
        let twin = try roll.add(DevelopResult(jpeg: Data([4]), negative: Data([8]), options: o, depth: nil), stock: .honey)
        XCTAssertNotEqual(twin.id, item.id)

        var changed = roll.recipe(for: item); changed.grainAmount = 0.5
        let updated = try roll.replace(item, stock: .coast, jpeg: Data([7, 7]), options: changed)
        XCTAssertEqual(updated.stockID, "coast")
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.url.path), "old print removed")
        XCTAssertEqual(try Data(contentsOf: updated.url), Data([7, 7]))
        XCTAssertEqual(roll.recipe(for: updated).grainAmount, 0.5)
        XCTAssertTrue(updated.hasNegative, "the negative is untouched")
        XCTAssertGreaterThan(updated.stamp, item.stamp)
    }

    /// On a phone the roll folder is reached through a symlink (/var → /private/var), so listed files are spelled
    /// differently from the frame's own URLs. A re-develop must still keep the print it just wrote.
    func testRedevelopKeepsPrintThroughSymlinkedFolder() throws {
        let fm = FileManager.default
        let real = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let link = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        defer { try? fm.removeItem(at: link); try? fm.removeItem(at: real) }
        let roll = RollStore(folder: link.appendingPathComponent("Roll"))
        let item = try roll.add(DevelopResult(jpeg: Data([1]), negative: Data([9]), options: DevelopOptions(), depth: nil), stock: .honey)
        let same = try roll.replace(item, stock: .honey, jpeg: Data([2]), options: DevelopOptions())
        XCTAssertEqual(try Data(contentsOf: same.url), Data([2]), "same stock: the new print is kept")
        let other = try roll.replace(same, stock: .coast, jpeg: Data([3]), options: DevelopOptions())
        XCTAssertEqual(try Data(contentsOf: other.url), Data([3]), "new stock: the new print is kept")
        XCTAssertFalse(fm.fileExists(atPath: same.url.path), "the old stock's print is removed")
        XCTAssertTrue(roll.printlessNegatives().isEmpty)
        roll.reload()
        XCTAssertEqual(roll.items.map(\.id), [item.id])
    }

    /// A frame that lost its print is found (so it can be re-made) and comes back once restored.
    func testPrintlessNegativeIsFoundAndRestored() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let roll = RollStore(folder: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try roll.add(DevelopResult(jpeg: Data([1]), negative: Data([9]), options: DevelopOptions(), depth: nil), stock: .honey)
        try FileManager.default.removeItem(at: item.url)
        roll.reload()
        XCTAssertTrue(roll.items.isEmpty)
        XCTAssertEqual(roll.printlessNegatives().map(\.base), [item.base])
        try roll.restorePrint(base: item.base, date: item.date, stock: .coast, jpeg: Data([5]), options: DevelopOptions())
        XCTAssertEqual(roll.items.map(\.id), [item.id])
        XCTAssertTrue(roll.printlessNegatives().isEmpty)
    }
}

final class TolerantSaveTests: XCTestCase {
    /// A custom stock saved before some settings existed still loads, with defaults for what's missing.
    func testOldCustomStockStillLoads() throws {
        let old = Data(#"{"id":"custom-old","name":"Beach","iso":200,"baseID":"coast","warmth":0.4}"#.utf8)
        let stock = try CustomStock.tolerant(from: old)
        XCTAssertEqual(stock.name, "Beach"); XCTAssertEqual(stock.warmth, 0.4); XCTAssertEqual(stock.grain, 1)
        let list = try CustomStock.tolerantList(from: Data("[\(String(decoding: old, as: UTF8.self))]".utf8))
        XCTAssertEqual(list.first?.id, "custom-old")
    }

    /// A recipe whose stock copy lacks a setting still reads, and keeps its real settings.
    func testRecipeWithOlderStockCopyStillReads() throws {
        let json = #"{"exposure":0,"grainAmount":1.7,"halation":true,"flare":true,"dateStamp":false,"frame":"white","date":800000000,"sceneReferred":true,"customStock":{"id":"custom-old","baseID":"honey"}}"#
        let r = try DevelopOptions.tolerant(from: Data(json.utf8), defaults: DevelopOptions())
        XCTAssertEqual(r.grainAmount, 1.7); XCTAssertEqual(r.frame, .white)
        XCTAssertEqual(r.customStock?.id, "custom-old"); XCTAssertEqual(r.customStock?.name, "My Stock")
    }

    /// An unreadable recipe makes a re-develop stop, never overwrite the frame with blank settings.
    func testUnreadableRecipeThrows() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let roll = RollStore(folder: dir)
        defer { try? FileManager.default.removeItem(at: dir) }
        let item = try roll.add(DevelopResult(jpeg: Data([1]), negative: Data([2]), options: DevelopOptions(), depth: nil), stock: .honey)
        try Data("not json".utf8).write(to: item.recipeURL)
        XCTAssertThrowsError(try roll.readRecipe(for: item))
    }
}

@MainActor
final class AppFlowTests: XCTestCase {
    private func makeModel() async throws -> (AppModel, RollItem, URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = AppModel(roll: RollStore(folder: dir))
        var o = DevelopOptions(); o.aspect = .r3x2; o.grainAmount = 0; o.date = Date(timeIntervalSince1970: 1_800_000_000)
        let scene = SimulatedScene.capture.transformed(by: CGAffineTransform(scaleX: 0.25, y: 0.25))
        let result = try await Darkroom.shared.develop(CapturedFrame(source: .image(scene, sceneReferred: false), metadata: [:]), stock: .honey, options: o)
        let item = try model.roll.add(result, stock: .honey)
        return (model, item, dir)
    }

    /// Two edits started back to back run in order, and the second starts from the first's result: the stock
    /// change survives the push edit that follows it.
    func testRedevelopsOfOneFrameRunInOrder() async throws {
        let (model, item, dir) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        async let first = model.reprint(item, stock: .coast, syncPhotos: false)
        async let second = model.reprint(item, syncPhotos: false) { $0.pushPull = 1 }
        _ = try await (first, second)
        let now = try XCTUnwrap(model.roll.item(id: item.id))
        XCTAssertEqual(now.stockID, "coast")
        XCTAssertEqual(model.roll.recipe(for: now).pushPull, 1)
        let prints = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(item.base) && $0.hasSuffix(".jpg") }
        XCTAssertEqual(prints.count, 1, "exactly one print per frame")
    }

    /// A frame deleted while it's being re-developed stays deleted.
    func testDeletedWhileDevelopingStaysDeleted() async throws {
        let (model, item, dir) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        let work = Task { try await model.reprint(item, stock: .coast, syncPhotos: false) }
        model.roll.delete(item)
        _ = await work.result
        let left = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(item.base) }
        XCTAssertTrue(left.isEmpty, "nothing written back: \(left)")
    }

    /// An edit to a frame saved in Photos is remembered on disk until Photos has it.
    func testPhotosUpdateIsRememberedOnDisk() async throws {
        let (model, item, dir) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.roll.setPhotosID("ASSET", for: item)
        try await model.reprint(item, syncPhotos: false) { $0.pushPull = 0.5 }
        XCTAssertEqual(model.roll.photosStaleItems().map(\.id), [item.id])
    }

    /// If a panorama's first shot can't be taken, panorama mode isn't left half-started with the camera locked.
    func testFailedFirstPanoShotLeavesNoPanorama() async throws {
        let (model, _, dir) = try await makeModel()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.panoShot()                        // the camera isn't running in tests, so the capture fails
        for _ in 0..<50 where model.pano != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(model.pano)
        XCTAssertFalse(model.captureBusy)
    }
}

import AVFoundation
import ImageIO
import UniformTypeIdentifiers

final class PortraitExportTests: XCTestCase {
    /// A capture like the Camera's: a sideways HEIC (EXIF orientation 6) with a disparity map stored sideways too.
    private func capture(width: Int = 400, height: Int = 300) throws -> Data {
        let ctx = CIContext()
        let picture = CIImage(color: CIColor(red: 0.4, green: 0.5, blue: 0.6)).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        let cg = try XCTUnwrap(ctx.createCGImage(picture, from: picture.extent))
        let (dw, dh) = (width / 4, height / 4)
        var values = [Float16](repeating: 0, count: dw * dh)
        for y in 0..<dh { for x in 0..<dw { values[y * dw + x] = Float16(0.2 + Double(x) / Double(dw)) } }  // nearer to the right
        let desc: [String: Any] = ["Width": dw, "Height": dh, "BytesPerRow": dw * 2, "PixelFormat": kCVPixelFormatType_DisparityFloat16]
        let meta = CGImageMetadataCreateMutable()
        CGImageMetadataRegisterNamespaceForPrefix(meta, "http://ns.apple.com/depthData/1.0/" as CFString, "depthData" as CFString, nil)
        CGImageMetadataSetValueWithPath(meta, nil, "depthData:Accuracy" as CFString, "relative" as CFString)
        CGImageMetadataSetValueWithPath(meta, nil, "depthData:Filtered" as CFString, "True" as CFString)
        CGImageMetadataSetValueWithPath(meta, nil, "depthData:Quality" as CFString, "high" as CFString)
        // The Camera's Portrait settings, which Photos needs for its Portrait editing.
        CGImageMetadataRegisterNamespaceForPrefix(meta, "http://ns.apple.com/depthBlurEffect/1.0/" as CFString, "depthBlurEffect" as CFString, nil)
        CGImageMetadataSetValueWithPath(meta, nil, "depthBlurEffect:SimulatedAperture" as CFString, "2.800000" as CFString)
        let info: [String: Any] = [kCGImageAuxiliaryDataInfoData as String: Data(bytes: values, count: values.count * 2),
                                   kCGImageAuxiliaryDataInfoDataDescription as String: desc,
                                   kCGImageAuxiliaryDataInfoMetadata as String: meta]
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cg, [kCGImagePropertyOrientation as String: 6,
                                              kCGImagePropertyExifDictionary as String: [kCGImagePropertyExifLensModel as String: "Test lens"]] as CFDictionary)
        CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeDisparity, info as CFDictionary)
        // The simulator has no HEVC still-image encoder; these run on a Mac or a phone.
        guard CGImageDestinationFinalize(dest) else { throw XCTSkip("No HEIC encoder here") }
        return out as Data
    }

    private func print(width: Int, height: Int) throws -> CGImage {
        let img = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(CIContext().createCGImage(img, from: img.extent))
    }

    func testPortraitCopyCarriesDepthAndPortraitMarking() throws {
        // The print is upright (300 × 400) like Latent's; the capture is stored sideways (400 × 300, orientation 6).
        let shot = try capture(), upright = try print(width: 300, height: 400)
        let heic = try XCTUnwrap(PortraitExport.heic(print: upright, capture: shot))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(heic as CFData, nil))
        let props = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any])
        XCTAssertEqual(props[kCGImagePropertyOrientation as String] as? Int, 1)
        let exif = try XCTUnwrap(props[kCGImagePropertyExifDictionary as String] as? [String: Any])
        XCTAssertEqual(exif[kCGImagePropertyExifCustomRendered as String] as? Int, PortraitExport.portraitRendered)
        XCTAssertEqual(exif[kCGImagePropertyExifLensModel as String] as? String, "Test lens", "camera metadata is kept")
        let info = try XCTUnwrap(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDisparity) as? [AnyHashable: Any])
        let depth = try AVDepthData(fromDictionaryRepresentation: info)
        // Its own IDs, different every time (Photos won't re-focus a portrait without them, or with a shared one).
        let maker = try XCTUnwrap(props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any])
        let id = try XCTUnwrap(maker[PortraitExport.imageUniqueID] as? String)
        XCTAssertNotNil(maker[PortraitExport.contentID] as? String)
        let again = try XCTUnwrap(PortraitExport.heic(print: upright, capture: shot))
        let props2 = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(CGImageSourceCreateWithData(again as CFData, nil)!, 0, nil) as? [String: Any])
        XCTAssertNotEqual((props2[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any])?[PortraitExport.imageUniqueID] as? String, id)
        let auxMeta = try XCTUnwrap(info[kCGImageAuxiliaryDataInfoMetadata]) as! CGImageMetadata
        XCTAssertEqual(CGImageMetadataCopyStringValueWithPath(auxMeta, nil, "depthBlurEffect:SimulatedAperture" as CFString) as String?,
                       "2.800000", "Portrait settings travel with the depth")
        // Turned upright with the print: now taller than wide.
        XCTAssertGreaterThan(CVPixelBufferGetHeight(depth.depthDataMap), CVPixelBufferGetWidth(depth.depthDataMap))
    }

    func testNoPortraitCopyWhenFramingDiffers() throws {
        // A square crop no longer lines up with the depth map: fall back to the normal JPEG.
        let shot = try capture(), square = try print(width: 300, height: 300)
        XCTAssertNil(PortraitExport.heic(print: square, capture: shot))
    }

    func testCroppedPrintGetsCroppedDepth() throws {
        let shot = try capture(), cropped = try print(width: 300, height: 200)
        // The middle band of the upright frame: full width, half height.
        let heic = try XCTUnwrap(PortraitExport.heic(print: cropped, capture: shot, crop: CGRect(x: 0, y: 0.25, width: 1, height: 0.5)))
        let src = try XCTUnwrap(CGImageSourceCreateWithData(heic as CFData, nil))
        let info = try XCTUnwrap(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDisparity) as? [AnyHashable: Any])
        let map = try AVDepthData(fromDictionaryRepresentation: info).depthDataMap
        let ratio = Double(CVPixelBufferGetWidth(map)) / Double(CVPixelBufferGetHeight(map))
        XCTAssertEqual(ratio, 1.5, accuracy: 0.05)
    }

    func testNoPortraitCopyWithoutDepth() throws {
        let img = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 40, height: 30))
        guard let data = CIContext().heifRepresentation(of: img, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {
            throw XCTSkip("No HEIC encoder here")
        }
        XCTAssertNil(PortraitExport.heic(print: try print(width: 40, height: 30), capture: data))
    }
}

final class PhysicalFilmTests: XCTestCase {
    private let lin = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
    private var film: PhysicalFilm { get throws { try XCTUnwrap(PhysicalFilm.load("gold200", bundle: Bundle(for: AppModel.self))) } }

    private func develop(_ rgb: [Double], lab: Bool = false, grain: Double = 0) throws -> [Float] {
        let ctx = CIContext(options: [.workingColorSpace: lin])
        let patch = CIImage(color: CIColor(red: rgb[0], green: rgb[1], blue: rgb[2], alpha: 1, colorSpace: lin)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        let out = try film.develop(patch, micronsPerPixel: 30, grain: grain, seed: 7, context: ctx, labCorrection: lab,
                                   autoLevel: false)
        var v = [Float](repeating: 0, count: 4)
        ctx.render(out, toBitmap: &v, rowBytes: 16, bounds: CGRect(x: 32, y: 32, width: 1, height: 1), format: .RGBAf, colorSpace: lin)
        return v
    }

    /// The GPU path matches the physical model (tools/film) on the patches baked into gold200.json.
    func testMatchesTheModel() throws {
        for t in try film.c.tests {
            let v = try develop(t.scene)
            for k in 0..<3 { XCTAssertEqual(Double(v[k]), t.print[k], accuracy: 0.03, "scene \(t.scene) channel \(k)") }
        }
    }

    func testGreyCardPrintsNeutral() throws {
        let v = try develop([0.18, 0.18, 0.18], lab: true)
        XCTAssertEqual(Double(v[0]), 0.2, accuracy: 0.02); XCTAssertEqual(Double(v[1]), 0.2, accuracy: 0.02)
        XCTAssertEqual(Double(v[2]), 0.2, accuracy: 0.02)
        XCTAssertEqual(v[3], 1, accuracy: 0.001, "opaque")
    }

    func testGrainVariesButAveragesOut() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin])
        let patch = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: lin)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 128, height: 128))
        let out = try film.develop(patch, micronsPerPixel: 10, grain: 1, seed: 3, context: ctx, labCorrection: false,
                                   autoLevel: false)
        var px = [Float](repeating: 0, count: 128 * 128 * 4)
        ctx.render(out, toBitmap: &px, rowBytes: 128 * 16, bounds: CGRect(x: 0, y: 0, width: 128, height: 128), format: .RGBAf, colorSpace: lin)
        let g = stride(from: 1, to: px.count, by: 4).map { Double(px[$0]) }
        let mean = g.reduce(0, +) / Double(g.count)
        let sd = (g.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(g.count)).squareRoot()
        XCTAssertEqual(mean, 0.2, accuracy: 0.03, "grain doesn't shift the tone")
        XCTAssertGreaterThan(sd, 0.003, "there is grain"); XCTAssertLessThan(sd, 0.05, "but not snow")
    }

    /// Grain shows in the mid-tones and fades toward black and white, as in real Gold 200 scans.
    func testGrainFadesTowardBlackAndWhite() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film
        func lStar(_ y: Double) -> Double { 116 * (y > 0.008856 ? cbrt(y) : 7.787 * y + 16.0 / 116) - 16 }
        func grain(_ v: Double) throws -> (l: Double, sd: Double) {
            let e = CGRect(x: 0, y: 0, width: 128, height: 128)
            let patch = CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: lin)!).cropped(to: e)
            let out = film.develop(patch, micronsPerPixel: 10, grain: 1, seed: 3, context: ctx, autoLevel: false)
            var px = [Float](repeating: 0, count: 128 * 128 * 4)
            ctx.render(out, toBitmap: &px, rowBytes: 128 * 16, bounds: e, format: .RGBAf, colorSpace: lin)
            let l = stride(from: 1, to: px.count, by: 4).map { lStar(Double(px[$0])) }, m = l.reduce(0, +) / Double(l.count)
            return (m, (l.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(l.count)).squareRoot())
        }
        let dark = try grain(0.01), mid = try grain(0.18), bright = try grain(1.2)
        XCTAssertLessThan(dark.l, 20); XCTAssertGreaterThan(bright.l, 85)
        XCTAssertGreaterThan(mid.sd, 0.5, "the mid-tones keep their grain")
        XCTAssertLessThan(dark.sd, mid.sd * 0.85)
        // measured before the print's white cap, which takes out about half of it (finished prints: L* sd 0.40, scans 0.67)
        // 366 scans hold more grain at L* 65-90 than the first 20 did, so the fade starts gentler than it was fitted to then
        XCTAssertLessThan(bright.sd, mid.sd * 0.9)
        XCTAssertGreaterThan(dark.sd, 0.05, "blacks aren't plastic")
    }

    /// Smoothing the sensor's colour noise doesn't spill a blown lamp's yellow onto what's beside it (it drew a yellow outline).
    func testColourSmoothingLeavesNoOutline() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film
        let e = CGRect(x: 0, y: 0, width: 400, height: 120), light = [1.25, 1.0, 0.45]
        func fill(_ v: Double, _ r: CGRect) -> CIImage {
            CIImage(color: CIColor(red: v * light[0], green: v * light[1], blue: v * light[2], colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!)!).cropped(to: r)
        }
        let scene = fill(12, CGRect(x: 0, y: 0, width: 200, height: 120)).composited(over: fill(0.5, e))
        func row(_ smooth: Double) -> [Float] {
            let out = film.develop(scene, micronsPerPixel: 9, grain: 0, seed: 1, context: ctx, chromaNoisePixels: smooth, stopAfter: 1)
            var px = [Float](repeating: 0, count: 400 * 4)
            ctx.render(out, toBitmap: &px, rowBytes: 400 * 16, bounds: CGRect(x: 0, y: 60, width: 400, height: 1), format: .RGBAf, colorSpace: nil)
            return px
        }
        let plain = row(0), smooth = row(4)
        for x in 185..<240 { for c in 0..<3 {
            XCTAssertEqual(smooth[x * 4 + c], plain[x * 4 + c], accuracy: 0.03, "x \(x) channel \(c)")
        } }
    }

    /// Under a lamp, pale olive shadows turn to brown; strong oranges, bright creams, real greens and cool colours stay.
    func testLampOliveTurnsBrown() {
        var t = PhysicalFilm.Tint(); t.lampRed = 0.65
        func run(_ l: Double, _ c: Double, _ h: Double) -> (c: Double, h: Double) {
            let r = t.deepen(l, c * cos(h * .pi / 180), c * sin(h * .pi / 180))
            return ((r.1 * r.1 + r.2 * r.2).squareRoot(), atan2(r.2, r.1) * 180 / .pi)
        }
        let olive = run(35, 18, 80)
        XCTAssertLessThan(olive.h, 66); XCTAssertGreaterThan(olive.h, 54); XCTAssertEqual(olive.c, 18, accuracy: 0.1)
        for (l, c, h) in [(55.0, 58.0, 58.0), (90, 20, 80), (40, 20, 135), (40, 20, 40), (40, 20, -100)] {
            XCTAssertEqual(run(l, c, h).h, h, accuracy: 0.5)
        }
        for l in stride(from: 15.0, through: 75, by: 10) { for c in [8.0, 20, 40] {      // no hue overtakes another: no bands
            var last = -1.0
            for h in stride(from: 40.0, through: 140, by: 1) { let x = run(l, c, h).h; XCTAssertGreaterThan(x, last, "L \(l) c \(c) h \(h)"); last = x }
        } }
    }

    /// Warm colours turn from orange to gold as they brighten, as in the scans; reds stay red, and neighbouring hues never cross.
    func testWarmColoursTurnGoldAsTheyBrighten() throws {
        let c = try film.c
        var lamp = PhysicalFilm.Tint(); lamp.gold = c.lampGold ?? 0; lamp.goldTop = c.lampGoldTop ?? 0; lamp.umber = c.lampUmber ?? 0
        XCTAssertGreaterThan(lamp.gold, 0); XCTAssertGreaterThan(lamp.umber, 0)
        func hue(_ l: Double, _ c: Double, _ h: Double) -> Double {
            let r = lamp.deepen(l, c * cos(h * .pi / 180), c * sin(h * .pi / 180)); return atan2(r.2, r.1) * 180 / .pi
        }
        var last = 0.0
        for l in [25.0, 45, 60, 75, 90] { let h = hue(l, 40, 66); XCTAssertGreaterThan(h, last, "L \(l)"); last = h }
        XCTAssertGreaterThan(last, 72); XCTAssertLessThan(hue(25, 40, 66), 62)
        for l in [25.0, 45, 70] { XCTAssertEqual(hue(l, 50, 32), 32, accuracy: 0.01) }
        // lamp-lit skin (hue 53-58 here, 34-53 in the scans) never turns yellow; a pumpkin, stronger in colour, does turn gold
        for (l, c, h) in [(74.0, 28.0, 56.0), (71, 35, 53), (64, 48, 56), (45, 51, 58)] { XCTAssertLessThan(hue(l, c, h), 63, "skin \(l) \(c) \(h)") }
        XCTAssertGreaterThan(hue(60, 72, 52), hue(60, 35, 52) + 3)
        for l in stride(from: 15.0, through: 95, by: 10) { for c in [15.0, 25, 45] {
            var last = -1.0
            for h in stride(from: 30.0, through: 110, by: 1) { let x = hue(l, c, h); XCTAssertGreaterThan(x, last, "L \(l) c \(c) h \(h)"); last = x }
        } }
    }

    /// Blues lean from violet toward cyan in daylight, foliage from yellow toward green; neither touches its neighbours.
    func testSkiesAndFoliageLandOnTheScans() throws {
        let c = try film.c
        var t = PhysicalFilm.Tint(); t.skyTurn = c.skyTurn ?? 0; t.greenTurn = c.greenTurn ?? 0; t.greenCalm = c.greenCalm ?? 0
        func run(_ l: Double, _ c: Double, _ h: Double) -> (c: Double, h: Double) {
            let r = t.deepen(l, c * cos(h * .pi / 180), c * sin(h * .pi / 180))
            return ((r.1 * r.1 + r.2 * r.2).squareRoot(), atan2(r.2, r.1) * 180 / .pi)
        }
        XCTAssertLessThan(run(70, 25, -100).h, -105)                 // a sky at hue 260 moves toward 250
        XCTAssertGreaterThan(run(45, 35, 110).h, 113); XCTAssertLessThan(run(45, 40, 116).c, 34)
        for h in [30.0, 60, 85, -40] { XCTAssertEqual(run(60, 30, h).h, h, accuracy: 0.01); XCTAssertEqual(run(60, 30, h).c, 30, accuracy: 0.01) }
        for (from, to) in [(80.0, 170.0), (-140, -50)] {
            var last = -200.0
            for h in stride(from: from, through: to, by: 1) { let x = run(60, 25, h).h; XCTAssertGreaterThan(x, last, "h \(h)"); last = x }
        }
    }

    /// Lamp shadows stay brown, as in real scans: more of their warmth is kept than daylight shadows keep, and only under a lamp.
    func testLampShadowsKeepTheirWarmth() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film
        let url = try XCTUnwrap(Bundle.main.url(forResource: "gold200", withExtension: "json"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        json["lampShadowWarmth"] = json["shadowWarmth"]
        let same = PhysicalFilm(c: try JSONDecoder().decode(PhysicalFilm.Constants.self, from: JSONSerialization.data(withJSONObject: json)),
                                lutA: film.lutA, lutS: film.lutS, lutC: film.lutC)
        func warmth(_ film: PhysicalFilm, _ daylight: Double, _ light: Double) -> Double {      // red over blue, relative to green, in a warm patch
            func fill(_ r: Double, _ g: Double, _ b: Double, _ box: CGRect) -> CIImage { CIImage(color: CIColor(red: r, green: g, blue: b, alpha: 1, colorSpace: lin)!).cropped(to: box) }
            let e = CGRect(x: 0, y: 0, width: 300, height: 100)
            let scene = fill(1.2 * light, light, 0.65 * light, CGRect(x: 0, y: 0, width: 100, height: 100))
                .composited(over: fill(3, 3, 3, CGRect(x: 100, y: 0, width: 100, height: 100))).composited(over: fill(0.02, 0.02, 0.02, e))
            let out = film.develop(scene, micronsPerPixel: 60, grain: 0, seed: 1, context: ctx, daylight: daylight)
            var px = [Float](repeating: 0, count: 4)
            ctx.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 40, y: 50, width: 1, height: 1), format: .RGBAf, colorSpace: lin)
            return Double((px[0] - px[2]) / max(px[1], 1e-5))
        }
        for light in [0.08, 0.12] {          // true shadow: the effect fades out by the mid-tones
            XCTAssertGreaterThan(warmth(film, 0, light), warmth(same, 0, light) * 1.1, "light \(light)")
            XCTAssertEqual(warmth(film, 1, light), warmth(same, 1, light), accuracy: 1e-4)
        }
    }

    /// Paper white keeps a trace of grain, lighter than the mid-tones', without getting darker or tinted.
    func testPaperWhiteKeepsATraceOfGrain() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film, e = CGRect(x: 0, y: 0, width: 160, height: 160)
        func grey(_ v: Double, _ r: CGRect) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: lin)!).cropped(to: r) }
        let scene = grey(6, CGRect(x: 0, y: 80, width: 160, height: 80)).composited(over: grey(0.18, e))
        func pixels(_ grain: Double) -> [Float] {
            let out = film.develop(scene, micronsPerPixel: 9, grain: grain, seed: 3, context: ctx, labCorrection: false, daylight: 1)
            var px = [Float](repeating: 0, count: 160 * 160 * 4)
            ctx.render(out, toBitmap: &px, rowBytes: 160 * 16, bounds: e, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            return px
        }
        /// rows count from the top: the white half comes first
        func stats(_ px: [Float], _ rows: Range<Int>) -> (mean: [Double], sd: Double) {
            let ch = (0..<3).map { c in rows.flatMap { y in (16..<144).map { Double(px[(y * 160 + $0) * 4 + c]) } } }
            let m = ch.map { $0.reduce(0, +) / Double($0.count) }
            return (m, (ch[1].map { ($0 - m[1]) * ($0 - m[1]) }.reduce(0, +) / Double(ch[1].count)).squareRoot())
        }
        let a = pixels(0), b = pixels(1), clean = stats(a, 10..<60), white = stats(b, 10..<60), mid = stats(b, 100..<150)
        XCTAssertGreaterThan(clean.mean[1], 0.9, "the test area should print near white")
        XCTAssertGreaterThan(white.sd, 0.002); XCTAssertLessThan(white.sd, mid.sd)
        for c in 0..<3 { XCTAssertEqual(white.mean[c], clean.mean[c], accuracy: 0.012) }
    }

    /// The grain added in paper white is the print's own grain carried on, not its opposite: where the two meet they once cancelled.
    func testWhiteGrainFollowsThePrintsGrain() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film, e = CGRect(x: 0, y: 0, width: 160, height: 160)
        func grey(_ v: Double, _ r: CGRect) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: lin)!).cropped(to: r) }
        /// what grain adds to the top half, printed white or mid-grey
        func top(_ upper: Double, _ lower: Double) -> [Double] {
            let scene = grey(upper, CGRect(x: 0, y: 80, width: 160, height: 80)).composited(over: grey(lower, e))
            let px = [0.0, 1.0].map { grain -> [Float] in
                let out = film.develop(scene, micronsPerPixel: 9, grain: grain, seed: 3, context: ctx, labCorrection: false, daylight: 1)
                var px = [Float](repeating: 0, count: 160 * 160 * 4)
                ctx.render(out, toBitmap: &px, rowBytes: 160 * 16, bounds: e, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                return px
            }
            var added: [Double] = []
            for y in 10..<60 {
                for x in 16..<144 {
                    let green = (y * 160 + x) * 4 + 1
                    added.append(Double(px[1][green] - px[0][green]))
                }
            }
            return added
        }
        let white = top(6, 0.18), mid = top(0.18, 6)
        func dot(_ a: [Double], _ b: [Double]) -> Double {
            let n = Double(a.count), ma = a.reduce(0, +) / n, mb = b.reduce(0, +) / n; return zip(a, b).reduce(0) { $0 + ($1.0 - ma) * ($1.1 - mb) }
        }
        XCTAssertGreaterThan(dot(white, mid) / (dot(white, white) * dot(mid, mid)).squareRoot(), 0.3)
    }

    /// The grain's colour part never carries brightness, whatever its two directions are set to.
    func testGrainColourHasNoBrightness() {
        let luma = [0.2126, 0.7152, 0.0722]
        for axes in [[1.0, 1.0], [1.5, 0.5]] {
            let rows = PhysicalFilm.grainColourRows(axes: axes, luma: luma)
            for i in 0..<3 { XCTAssertEqual((0..<3).reduce(0) { $0 + luma[$1] * rows[$1][i] }, 0, accuracy: 1e-9) }
        }
        XCTAssertEqual(PhysicalFilm.grainColourRows(axes: [1, 1], luma: luma)[1][1], 1 - 0.7152, accuracy: 1e-9)
    }

    /// A small picture (each pixel covers more film) shows finer, weaker grain than a full-size one, and no tint from it.
    func testGrainOnSmallPictures() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film, e = CGRect(x: 0, y: 0, width: 684, height: 1024)
        func stats(_ um: Double, _ grain: Double) -> (mean: [Double], sd: Double) {
            let patch = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: lin)!).cropped(to: e)
            let out = film.develop(patch, micronsPerPixel: um, grain: grain, seed: 3, context: ctx, autoLevel: false)
            var px = [Float](repeating: 0, count: 256 * 256 * 4)
            ctx.render(out, toBitmap: &px, rowBytes: 256 * 16, bounds: CGRect(x: 200, y: 300, width: 256, height: 256), format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let ch = (0..<3).map { c in stride(from: c, to: px.count, by: 4).map { Double(px[$0]) } }
            let m = ch.map { $0.reduce(0, +) / Double($0.count) }
            return (m, (ch[1].map { ($0 - m[1]) * ($0 - m[1]) }.reduce(0, +) / Double(ch[1].count)).squareRoot())
        }
        let full = stats(9, 1), clean = stats(35, 0), small = stats(35, 1), heavy = stats(35, 4)
        XCTAssertGreaterThan(small.sd, 0.002)
        XCTAssertLessThan(small.sd, full.sd)
        XCTAssertLessThan(heavy.sd, 0.08)
        for c in 0..<3 { XCTAssertEqual(heavy.mean[c], clean.mean[c], accuracy: 0.02) }
    }

    /// Daylight prints are set for the subject: the same dark object prints brighter in the middle than off at the edge.
    func testBrightnessFollowsTheMiddle() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film, e = CGRect(x: 0, y: 0, width: 400, height: 400)
        func grey(_ v: Double, _ r: CGRect) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: lin)!).cropped(to: r) }
        func subject(at x: CGFloat) -> Float {
            let r = CGRect(x: x, y: 80, width: 180, height: 240)
            let half = grey(0.12, CGRect(x: 0, y: 0, width: 400, height: 200)).composited(over: grey(0.3, e))
            let out = film.develop(grey(0.05, r).composited(over: half), micronsPerPixel: 60, grain: 0, seed: 1, context: ctx, labCorrection: false, daylight: 1)
            var px = [Float](repeating: 0, count: 4)
            ctx.render(out.cropped(to: r.insetBy(dx: 40, dy: 60)).applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: r.insetBy(dx: 40, dy: 60))]),
                       toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: lin)
            return px[1]
        }
        XCTAssertGreaterThan(subject(at: 110), subject(at: 0) * 1.05)
    }

    /// Dull highlights come up without going flat, reversing tones or touching the mids; blank white stops at paper white.
    func testHighlightsRiseWithoutBurning() {
        for (top, raise) in [(61.0, 9.0), (78, 9), (87, 5), (99, 0)] {
            let f = { (l: Double) in PhysicalFilm.highlight(l, top: top, raise: raise, white: 97) }
            XCTAssertEqual(f(100), 97, accuracy: 0.01)
            XCTAssertEqual(f(20), 20, accuracy: 0.01)
            XCTAssertGreaterThan(f(top), min(top + raise - 1.8, 95))
            var last = -1.0
            for i in 0...200 { let v = f(Double(i) / 2); XCTAssertGreaterThan(v, last, "at \(Double(i) / 2), top \(top)"); last = v }
            if raise > 0 { XCTAssertGreaterThan(f(top) - f(top - 10), 9, "a pale sky keeps its tone") }
        }
    }

    /// Strong reds print darker and turn to orange, not pink, as they lighten; skin, greys, blues and greens stay put.
    func testRedsPrintDeep() {
        var t = PhysicalFilm.Tint(); t.redDensity = 1
        func at(_ l: Double, _ c: Double, _ h: Double) -> (l: Double, c: Double, h: Double) {
            let o = t.deepen(l, c * cos(h * .pi / 180), c * sin(h * .pi / 180))
            return (o.0, (o.1 * o.1 + o.2 * o.2).squareRoot(), atan2(o.2, o.1) * 180 / .pi)
        }
        let berry = at(52, 77, 33), light = at(58, 69, 28)
        XCTAssertLessThan(berry.l, 45); XCTAssertLessThan(berry.c, 66); XCTAssertGreaterThan(light.h, 36)
        for (l, c, h) in [(65.0, 25.0, 52.0), (50, 3, 20), (45, 50, -100), (50, 40, 120), (55, 60, 60)] {
            let o = at(l, c, h)
            XCTAssertEqual(o.l, l, accuracy: 0.01); XCTAssertEqual(o.c, c, accuracy: 0.01); XCTAssertEqual(o.h, h, accuracy: 0.01)
        }
        // no tone reversals along a red getting lighter and stronger
        var last = -1.0
        for i in 0...60 { let v = at(10 + Double(i), 20 + Double(i), 32).l; XCTAssertGreaterThan(v, last); last = v }
        // under a lamp a yellowed white loses colour, a hand keeps its own
        var lamp = PhysicalFilm.Tint(); lamp.lampWhites = 0.45
        let white = lamp.deepen(75, 5, 20), hand = lamp.deepen(55, 24, 26)
        XCTAssertLessThan(white.2, 16); XCTAssertEqual((hand.1 * hand.1 + hand.2 * hand.2).squareRoot(), (24.0 * 24 + 26 * 26).squareRoot(), accuracy: 0.5)
    }

    /// A frame an odd number of pixels wide gets the same grain as an even one, and no tint from it.
    func testGrainOnOddSizedFrames() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film
        func stats(_ w: Int, grain: Double) -> (mean: [Double], sd: Double) {
            let e = CGRect(x: 0, y: 0, width: w, height: 901)
            let patch = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, alpha: 1, colorSpace: lin)!).cropped(to: e)
            let out = film.develop(patch, micronsPerPixel: 10, grain: grain, seed: 3, context: ctx, autoLevel: false)
            var px = [Float](repeating: 0, count: 256 * 256 * 4)
            ctx.render(out, toBitmap: &px, rowBytes: 256 * 16, bounds: CGRect(x: 300, y: 300, width: 256, height: 256), format: .RGBAf,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
            let ch = (0..<3).map { c in stride(from: c, to: px.count, by: 4).map { Double(px[$0]) } }
            let m = ch.map { $0.reduce(0, +) / Double($0.count) }
            return (m, (ch[1].map { ($0 - m[1]) * ($0 - m[1]) }.reduce(0, +) / Double(ch[1].count)).squareRoot())
        }
        let clean = stats(901, grain: 0), odd = stats(901, grain: 1), even = stats(900, grain: 1)
        for c in 0..<3 { XCTAssertEqual(odd.mean[c], clean.mean[c], accuracy: 0.012) }
        XCTAssertGreaterThan(even.sd, 0.004)
        XCTAssertEqual(odd.sd / even.sd, 1, accuracy: 0.15)
    }

    /// The grain carries colour at every tone, without tinting the area it sits on.
    func testGrainHasColourButNoTint() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film, e = CGRect(x: 0, y: 0, width: 192, height: 192)
        XCTAssertGreaterThan(film.c.grainColourStrength(luminance: 0.01), film.c.grainStrength(luminance: 0.01) * 1.5)
        for v in [0.02, 0.18, 0.6] {
            let patch = CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: lin)!).cropped(to: e)
            func pixels(_ grain: Double) -> [[Double]] {
                let out = film.develop(patch, micronsPerPixel: 10, grain: grain, seed: 3, context: ctx, autoLevel: false)
                var px = [Float](repeating: 0, count: 192 * 192 * 4)
                ctx.render(out, toBitmap: &px, rowBytes: 192 * 16, bounds: e, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
                return (0..<3).map { c in stride(from: c, to: px.count, by: 4).map { Double(px[$0]) } }
            }
            func mean(_ x: [Double]) -> Double { x.reduce(0, +) / Double(x.count) }
            let clean = pixels(0), grainy = pixels(1)
            for (a, b) in [(0, 1), (2, 1)] {
                let d = zip(grainy[a], grainy[b]).map { $0 - $1 }, m = mean(d)
                XCTAssertEqual(m, mean(clean[a]) - mean(clean[b]), accuracy: 0.012, "tint at \(v)")
                XCTAssertGreaterThan(mean(d.map { ($0 - m) * ($0 - m) }).squareRoot(), 0.002, "colour at \(v)")
            }
        }
    }

    /// Mid-tone contrast spreads tones around the frame's middle, never reverses them, and leaves black, white and the
    /// middle itself alone.
    func testMidContrastKeepsTheEndsAndTheMiddle() {
        func y(_ l: Double) -> Double { l > 8 ? pow((l + 16) / 116, 3) : l / 903.3 }
        func l(_ y: Double) -> Double { y > 0.008856 ? 116 * cbrt(y) - 16 : 903.3 * y }
        for pivot in [20.0, 32, 44] {
            let f = { (v: Double) in l(y(v) * PhysicalFilm.contrastGain(y(v), 0.35, pivot: pivot)) }
            XCTAssertEqual(f(pivot), pivot, accuracy: 0.05)
            XCTAssertEqual(f(2), 2, accuracy: 0.8); XCTAssertEqual(f(98), 98, accuracy: 0.8)
            XCTAssertGreaterThan(f(pivot + 5) - f(pivot - 5), 12.5, "more contrast in the middle")
            for v in stride(from: 1.0, to: 99, by: 1) { XCTAssertGreaterThan(f(v + 1), f(v), "tones stay in order") }
        }
        XCTAssertEqual(PhysicalFilm.contrastGain(0.2, 0), 1)
    }

    /// The colour finish: muted colours gain, strong ones and pinkish greys don't; pale greys turn cream; under lamps dark
    /// greys lose the cast and coloured things keep theirs.
    func testColourFinish() {
        func chroma(_ v: (Double, Double)) -> Double { (v.0 * v.0 + v.1 * v.1).squareRoot() }
        let day = PhysicalFilm.Tint(vibrance: 0.5, highlightWarmth: 3), lamp = PhysicalFilm.Tint(castFade: 0.6)
        XCTAssertGreaterThan(chroma(day.applyLab(45, -8, 9)), 12 * 1.35, "dull grass gets richer")
        XCTAssertEqual(chroma(day.applyLab(45, 40, 35)), chroma((40, 35)), accuracy: 0.5, "strong red stays")
        XCTAssertLessThan(chroma(day.applyLab(40, 5, -3)), chroma((5, -3)) * 1.1, "lavender grey isn't brought out")
        let sky = day.applyLab(80, 0, -2.5); XCTAssertEqual(sky.1, 0.5, accuracy: 0.5)
        XCTAssertLessThan(day.applyLab(75, 0, -30).1, -29.9, "blue sky stays blue")
        XCTAssertLessThan(lamp.applyLab(15, 2, 8).1, 4); XCTAssertEqual(lamp.applyLab(30, 20, 32).1, 32, accuracy: 0.01)
        XCTAssertFalse(PhysicalFilm.Tint().isActive)
        // a dense negative's cold greys turn neutral; colours and warm greys stay
        var dense = PhysicalFilm.Tint(); dense.denseWarm = 6
        XCTAssertEqual(dense.applyLab(30, 0, -5).1, 1, accuracy: 0.5)
        let greys = stride(from: -40.0, through: 40, by: 0.5).map { dense.applyLab(30, 0, $0).1 }
        XCTAssertTrue(zip(greys, greys.dropFirst()).allSatisfy { $0 < $1 })
        XCTAssertEqual(dense.applyLab(30, 10, -25).1, -25, accuracy: 0.1)
        XCTAssertEqual(dense.applyLab(30, 1, 14).1, 14, accuracy: 0.1)
        // chroma keeps its order, so gradients stay smooth
        for t in [day, lamp] {
            for l in [15.0, 30, 60, 85] {
                var last = -1.0
                for c in stride(from: 0.0, to: 60, by: 0.5) { let v = t.applyLab(l, 0, c).1; XCTAssertGreaterThan(v, last); last = v }
            }
        }
        for rgb in [[0.18, 0.18, 0.18], [0.4, 0.1, 0.05]] {
            let out = PhysicalFilm.Tint(castFade: 0.0001).apply(rgb)
            for k in 0..<3 { XCTAssertEqual(out[k], rgb[k], accuracy: 0.002) }
        }
    }

    /// Beside a white sky a weak blue outline goes; a real blue sky, warm things and dark things stay.
    func testSkyFringeLeavesRealBlue() {
        XCTAssertGreaterThan(PhysicalFilm.calmFringe(75, -3, -10, 1).1, 1)
        XCTAssertEqual(PhysicalFilm.calmFringe(70, -8, -44, 1).1, -44, accuracy: 0.01)
        XCTAssertEqual(PhysicalFilm.calmFringe(75, 5, 12, 1).1, 12, accuracy: 0.01)
        XCTAssertEqual(PhysicalFilm.calmFringe(20, 0, -10, 1).1, -10, accuracy: 0.01)
    }

    /// A calmed outline takes the open sky's own tint, not one cream for every sky; stray strong colours are never spread.
    func testCalmedOutlinesMatchTheirSky() {
        for sky in [(92.0, -0.5, -5.0), (94.0, 0.5, 0.0), (92.0, 1.0, 4.0)] {
            let t = PhysicalFilm.skyTint(sky.0, sky.1, sky.2, 1).map { $0 * 0.8 }
            _ = PhysicalFilm.Tint.lab(t) { l, a, b in XCTAssertEqual(b, sky.2, accuracy: 0.6); return (l, a, b) }
        }
        XCTAssertEqual(PhysicalFilm.skyTint(80, 0, -40, 1)[2], PhysicalFilm.skyTint(80, 0, -7, 1)[2], accuracy: 1e-9)
        XCTAssertEqual(PhysicalFilm.skyTint(80, 0, -7, 0)[2], PhysicalFilm.skyTint(80, 0, 0, 1)[2], accuracy: 1e-9)
        XCTAssertEqual(PhysicalFilm.calmFringe(75, -3, -10, 1, to: 1).1, 1, accuracy: 0.01)
        XCTAssertEqual(PhysicalFilm.calmFringe(75, -3, 1.5, 1, to: 1).1, 1.5, accuracy: 0.01)
    }

    /// Daylight skin turns from pink toward gold and keeps its lightness; ripe berries stay red. Yellowish leaves turn green, dry
    /// grass and deep greens stay. Neither turn may swap the order of close hues (that shows as patches).
    func testSkinAndLeavesTurnWithoutPatches() {
        func turned(_ set: (inout PhysicalFilm.Tint) -> Void, _ l: Double, _ c: Double, _ h: Double) -> (l: Double, c: Double, h: Double) {
            var t = PhysicalFilm.Tint(); set(&t)
            let v = t.deepen(l, c * cos(h * .pi / 180), c * sin(h * .pi / 180))
            return (v.0, hypot(v.1, v.2), atan2(v.2, v.1) * 180 / .pi)
        }
        let skin = { (t: inout PhysicalFilm.Tint) in t.skinTurn = 15; t.skinCalm = 0.25 }, leaf = { (t: inout PhysicalFilm.Tint) in t.leafTurn = 8 }
        let pine = { (t: inout PhysicalFilm.Tint) in t.pineTurn = 12; t.leafTurn = 8; t.greenTurn = 7 }
        XCTAssertGreaterThan(turned(pine, 50, 27, 93).h, 101, "mustard pines turn green")
        XCTAssertEqual(turned(pine, 45, 30, 78).h, 78, accuracy: 0.1, "reeds stay"); XCTAssertEqual(turned(pine, 84, 70, 95).h, 97, accuracy: 3, "a bright yellow leaf stays")
        XCTAssertEqual(turned(skin, 61, 42, 43).h, 54, accuracy: 4)
        XCTAssertEqual(turned(skin, 61, 42, 43).l, 61, accuracy: 0.01)
        XCTAssertGreaterThan(turned(skin, 61, 42, 43).c, 34, "skin isn't washed out")
        XCTAssertEqual(turned(skin, 40, 70, 36).h, 36, accuracy: 0.1)
        XCTAssertGreaterThan(turned(leaf, 50, 30, 110).h, 115)
        XCTAssertEqual(turned(leaf, 50, 30, 95).h, 95, accuracy: 0.1); XCTAssertEqual(turned(leaf, 30, 25, 135).h, 135, accuracy: 0.1)
        for (set, range) in [(skin, stride(from: -40.0, through: 90, by: 1)), (leaf, stride(from: 85.0, through: 170, by: 1)), (pine, stride(from: 70.0, through: 170, by: 1))] {
            let hues = range.map { turned(set, 60, 35, $0).h }
            XCTAssertTrue(zip(hues, hues.dropFirst()).allSatisfy { $0 < $1 })
        }
    }

    /// Clouds in a pale sky gain light and dark; a dark tree beside the sky leaves no glow, and stays as it was.
    func testSkyToneBringsCloudsBackWithoutGlow() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), base = try film
        let url = try XCTUnwrap(Bundle.main.url(forResource: "gold200", withExtension: "json"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func made(_ k: Double) throws -> PhysicalFilm {
            json["skyTone"] = k
            return PhysicalFilm(c: try JSONDecoder().decode(PhysicalFilm.Constants.self, from: JSONSerialization.data(withJSONObject: json)),
                                lutA: base.lutA, lutS: base.lutS, lutC: base.lutC)
        }
        // a pale sky with one darker cloud, over a dark tree line
        let e = CGRect(x: 0, y: 0, width: 600, height: 300)
        func fill(_ v: Double, _ r: CGRect) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, colorSpace: lin)!).cropped(to: r) }
        let scene = fill(0.02, CGRect(x: 0, y: 0, width: 600, height: 100))
            .composited(over: fill(0.6, CGRect(x: 100, y: 170, width: 60, height: 60))).composited(over: fill(0.75, e))
        func read(_ f: PhysicalFilm, _ x: Int, _ y: Int) -> Double {
            let out = f.develop(scene, micronsPerPixel: 30, grain: 0, seed: 1, context: ctx, labCorrection: false)
            var px = [Float](repeating: 0, count: 4)
            ctx.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: lin)
            return Double(px[1])
        }
        let off = try made(0), on = try made(1.2)
        XCTAssertGreaterThan(read(on, 100 + 90, 200) - read(on, 130, 200), (read(off, 190, 200) - read(off, 130, 200)) * 1.2, "the cloud shows more")
        XCTAssertEqual(read(on, 450, 110), read(off, 450, 110), accuracy: 0.02, "no glow above the trees")
        XCTAssertEqual(read(on, 450, 50), read(off, 450, 50), accuracy: 0.002, "the trees are as they were")
    }

    /// Gold 200 with some constants changed, and the green of single pixels of what it makes of a scene.
    private func varied(_ changes: [String: Any]) throws -> PhysicalFilm {
        let base = try film, url = try XCTUnwrap(Bundle.main.url(forResource: "gold200", withExtension: "json"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for (k, v) in changes { json[k] = v }
        return PhysicalFilm(c: try JSONDecoder().decode(PhysicalFilm.Constants.self, from: JSONSerialization.data(withJSONObject: json)),
                            lutA: base.lutA, lutS: base.lutS, lutC: base.lutC)
    }
    private func pixels(_ f: PhysicalFilm, _ scene: CIImage, _ at: [(Int, Int)], daylight: Double = 1, clip: Double? = nil) -> [SIMD3<Double>] {
        let ctx = CIContext(options: [.workingColorSpace: lin])
        let out = f.develop(scene, micronsPerPixel: 30, grain: 0, seed: 1, context: ctx, labCorrection: false, clipLuminance: clip, daylight: daylight)
        return at.map { x, y in
            var px = [Float](repeating: 0, count: 4)
            ctx.render(out, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBAf, colorSpace: lin)
            return SIMD3(Double(px[0]), Double(px[1]), Double(px[2]))
        }
    }
    private func fill(_ v: Double, _ r: CGRect) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, colorSpace: lin)!).cropped(to: r) }

    /// A backlit frame: the ground is lifted as before, the grey of the clouds isn't lifted with it.
    func testBacklitSkyKeepsItsTone() throws {
        // dark ground under white cloud with a big grey patch in it
        let scene = fill(0.12, CGRect(x: 0, y: 0, width: 600, height: 340)).composited(over: fill(0.7, CGRect(x: 200, y: 420, width: 200, height: 120)))
            .composited(over: fill(3, CGRect(x: 0, y: 0, width: 600, height: 600)))
        let at = [(300, 60), (300, 480), (60, 560)]
        let off = pixels(try varied(["skyHold": 0]), scene, at), on = pixels(try varied(["skyHold": 0.7]), scene, at)
        XCTAssertEqual(on[0].y, off[0].y, accuracy: 0.01, "the ground")
        XCTAssertLessThan(on[1].y, off[1].y * 0.93, "the grey cloud")
        XCTAssertEqual(on[2].y, off[2].y, accuracy: 0.02, "the white cloud")
    }

    /// The sun glinting off a car roof leaves no orange blob; a lamp in the evening glows as it did.
    func testSunGlintsDontGlowLikeLamps() throws {
        let scene = fill(6, CGRect(x: 298, y: 298, width: 5, height: 5)).composited(over: fill(0.15, CGRect(x: 0, y: 0, width: 600, height: 600)))
        let full = try varied(["sunBoost": 1]), less = try varied(["sunBoost": 0.15]), at = [(300, 308), (300, 60)]
        func glow(_ f: PhysicalFilm, _ daylight: Double) -> Double { let p = pixels(f, scene, at, daylight: daylight, clip: 6); return p[0].x - p[1].x }
        XCTAssertGreaterThan(glow(full, 1), 0.02)
        XCTAssertLessThan(glow(less, 1), glow(full, 1) * 0.5)
        XCTAssertEqual(glow(less, 0), glow(full, 0), accuracy: 0.001)
    }

    /// A wall lit by a lamp keeps the tone its negative holds: brighter still prints brighter. The room and daylight are as they were.
    func testLampLitWallKeepsItsTone() throws {
        // (small, as in a photo: a lit half of the frame is held down by the auto level and never burnt out)
        let scene = fill(5, CGRect(x: 100, y: 400, width: 60, height: 60)).composited(over: fill(14, CGRect(x: 400, y: 400, width: 60, height: 60)))
            .composited(over: fill(0.1, CGRect(x: 0, y: 0, width: 600, height: 600)))
        let off = try varied(["lampRolloff": NSNull()]), on = try varied(["lampRolloff": [1.0, 0.35]]), at = [(130, 430), (430, 430), (300, 60)]
        let was = pixels(off, scene, at, daylight: 0, clip: 15), now = pixels(on, scene, at, daylight: 0, clip: 15)
        XCTAssertGreaterThan(now[1].y - now[0].y, was[1].y - was[0].y + 0.02, "tone between the lit parts: \(was) \(now)")
        XCTAssertLessThan(now[0].y, was[0].y)
        XCTAssertEqual(now[2].y, was[2].y, accuracy: 0.01, "the room")
        XCTAssertEqual(pixels(on, scene, at, clip: 15)[0].y, pixels(off, scene, at, clip: 15)[0].y, accuracy: 0.0005, "daylight")
    }

    /// Grain past the film's own is held back on a plain, mid-dark wall; at real strength, in texture, in the lights and in deep shadow it isn't.
    func testPlainWallsTakeLessOfTheExtraGrain() throws {
        let f = try varied(["plainHold": 0.8]), r = CGRect(x: 0, y: 0, width: 400, height: 400)
        XCTAssertEqual(f.c.plainGrain(asked: 1), 1); XCTAssertEqual(f.c.plainGrain(asked: 0.5), 1)
        XCTAssertEqual(f.c.plainGrain(asked: 1.5) * 1.5, 1.1, accuracy: 0.001)
        let steps = stride(from: 0.5, through: 4, by: 0.1).map { f.c.plainGrain(asked: $0) * $0 }
        XCTAssertTrue(zip(steps, steps.dropFirst()).allSatisfy { $0 < $1 }, "more is still more")
        let ctx = CIContext(options: [.workingColorSpace: NSNull()])
        func weight(_ tone: CIImage) -> Double {
            var px = [Float](repeating: 0, count: 4)
            ctx.render(f.plainWeight(tone, um: 10, kept: 0.7, extent: r), toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 200, y: 200, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
            return Double(px[0])
        }
        func flat(_ v: Double) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v)).cropped(to: r) }
        XCTAssertEqual(weight(flat(0.42)), 0.7, accuracy: 0.02, "a plain wall")
        XCTAssertEqual(weight(flat(0.85)), 1, accuracy: 0.01, "a white wall"); XCTAssertEqual(weight(flat(0.1)), 1, accuracy: 0.01, "deep shadow")
        let checks = CIFilter(name: "CICheckerboardGenerator", parameters: ["inputWidth": 6, "inputColor0": CIColor(red: 0.36, green: 0.36, blue: 0.36), "inputColor1": CIColor(red: 0.48, green: 0.48, blue: 0.48)])!.outputImage!.cropped(to: r)
        XCTAssertEqual(weight(checks), 1, accuracy: 0.02, "texture")
    }

    /// A green tinge in a grey is a cast: it's eased, not brought out. Grass, warm and cool greys stay, and colours don't jump as they strengthen.
    func testGreenTingeInGreysIsNotBroughtOut() {
        var off = PhysicalFilm.Tint(); off.vibrance = 0.5
        var on = off; on.greyGreen = 0.65
        XCTAssertLessThan(off.applyLab(55, -2, 2).0, -2.05); XCTAssertGreaterThan(on.applyLab(55, -2, 2).0, -1.2)
        for (a, b) in [(-9.0, 16.0), (2, 3), (0, 5), (-3, -8)] {
            let x = off.applyLab(55, a, b), y = on.applyLab(55, a, b)
            XCTAssertEqual(x.0, y.0, accuracy: 0.01); XCTAssertEqual(x.1, y.1, accuracy: 0.01)
        }
        let run = stride(from: 0.0, through: 30, by: 0.5).map { on.applyLab(55, -0.6 * $0, 0.8 * $0).0 }
        XCTAssertTrue(zip(run, run.dropFirst()).allSatisfy { $0 > $1 - 0.05 })
    }

    /// Strong blue fades as the sky gets lighter; weak or deep blues and every other colour stay, and no two strengths change places.
    func testBrightBluesFade() {
        var t = PhysicalFilm.Tint(); t.skyTurn = 0.001; t.skyPale = 0.65
        func chroma(_ l: Double, _ c: Double, _ h: Double) -> Double {
            let r = t.deepen(l, c * cos(h * .pi / 180), c * sin(h * .pi / 180)); return (r.1 * r.1 + r.2 * r.2).squareRoot()
        }
        XCTAssertLessThan(chroma(75, 34, -110), 28); XCTAssertLessThan(chroma(85, 30, -110), chroma(75, 30, -110))
        XCTAssertEqual(chroma(75, 14, -110), 14, accuracy: 0.01); XCTAssertEqual(chroma(40, 45, -110), 45, accuracy: 0.01)
        for h in [30.0, 80, 130, -30] { XCTAssertEqual(chroma(75, 34, h), 34, accuracy: 0.01) }
        let run = stride(from: 0.0, through: 60, by: 1).map { chroma(75, $0, -110) }
        XCTAssertTrue(zip(run, run.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// The lab's colour drifts slowly along a roll: frames seconds apart match, frames hours apart need not, and it never goes further.
    func testRollDriftIsSharedByNeighbours() {
        let start: UInt64 = 1_797_629_500_000
        var warm: [Double] = []
        for i in 0..<500 {
            let t = start + UInt64(i) * 3_600_000, a = PhysicalFilm.rollDrift(t), b = PhysicalFilm.rollDrift(t + 5000)
            XCTAssertEqual(a.warm, b.warm, accuracy: 0.03); XCTAssertEqual(a.tint, b.tint, accuracy: 0.03)
            XCTAssertLessThanOrEqual(max(abs(a.warm), abs(a.tint)), 1)
            warm.append(a.warm)
        }
        let mean = warm.reduce(0, +) / 500, spread = (warm.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / 500).squareRoot()
        XCTAssertEqual(mean, 0, accuracy: 0.07); XCTAssertGreaterThan(spread, 0.25)
    }

    /// Bare branches thin enough to read pale against a pale sky are not cloud: the cloud step must not sink them into a grey fog.
    func testSkyToneLeavesFineTwigsAlone() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), base = try film
        let url = try XCTUnwrap(Bundle.main.url(forResource: "gold200", withExtension: "json"))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        func made(_ k: Double) throws -> PhysicalFilm {
            json["skyTone"] = k
            return PhysicalFilm(c: try JSONDecoder().decode(PhysicalFilm.Constants.self, from: JSONSerialization.data(withJSONObject: json)),
                                lutA: base.lutA, lutS: base.lutS, lutC: base.lutC)
        }
        func fill(_ v: Double, _ r: CGRect) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, colorSpace: lin)!).cropped(to: r) }
        // a crown of twigs, two pixels in every six, under a pale sky
        let e = CGRect(x: 0, y: 0, width: 600, height: 300)
        var scene = fill(0.75, e)
        for x in stride(from: 200, to: 400, by: 6) { scene = fill(0.3, CGRect(x: x, y: 0, width: 2, height: 150)).composited(over: scene) }
        func crown(_ f: PhysicalFilm) -> Double {
            let out = f.develop(scene, micronsPerPixel: 30, grain: 0, seed: 1, context: ctx, labCorrection: false)
            let mean = out.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(x: 260, y: 90, z: 78, w: 40)])
            var px = [Float](repeating: 0, count: 4)
            ctx.render(mean, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: lin)
            return Double(px[1])
        }
        let off = crown(try made(0)), on = crown(try made(1.2))
        XCTAssertGreaterThan(on, off * 0.96, "twigs keep the light they had")
    }

    /// A render the GPU dropped reads back as zeros (or stays unwritten): taken for real, the grain was then printed many times too strong.
    func testDroppedReadbackIsNotTakenForPixels() throws {
        XCTAssertFalse(PhysicalFilm.rendered([Float](repeating: 0, count: 400)))
        XCTAssertFalse(PhysicalFilm.rendered([Float](repeating: .nan, count: 400)))
        let ctx = CIContext(options: [.workingColorSpace: lin])
        let grey = CIImage(color: CIColor(red: 0.25, green: 0.5, blue: 0.75, colorSpace: lin)!).cropped(to: CGRect(x: 0, y: 0, width: 20, height: 10))
        let px = try XCTUnwrap(PhysicalFilm.readBack(grey, grey.extent, context: ctx))
        XCTAssertEqual(px.count, 800); XCTAssertEqual(px[1], 0.5, accuracy: 0.01)
        // nothing there at all: no answer rather than zeros
        XCTAssertNil(PhysicalFilm.readBack(CIImage.empty(), grey.extent, context: ctx))
    }

    /// Weak blues on branches turn grey; the blue of paint or cloth, and warm colours, stay.
    func testTwigBlueSparesStrongAndWarmColours() throws {
        let n = 33, cube = PhysicalFilm.twigBlueCube(0.6, dimension: n)
        let v = cube.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        func out(_ r: Int, _ g: Int, _ b: Int) -> [Float] { let o = ((b * n + g) * n + r) * 4; return [v[o], v[o + 1], v[o + 2]] }
        func moved(_ r: Int, _ g: Int, _ b: Int) -> Float { let o = out(r, g, b); return max(abs(o[0] - Float(r) / 32), abs(o[1] - Float(g) / 32), abs(o[2] - Float(b) / 32)) }
        let twig = out(12, 13, 16)
        XCTAssertLessThan(twig[2] - twig[0], 0.6 * 4 / 32, "a bluish branch loses much of its blue")
        XCTAssertLessThan(moved(4, 8, 28), 0.02, "strong blue stays")
        XCTAssertLessThan(moved(20, 14, 8), 0.01, "brown stays")
    }

    /// The daylight lift brightens the mid-tones and leaves deep shadows down.
    func testLiftLeavesDeepShadowsDown() throws {
        XCTAssertGreaterThan(PhysicalFilm.liftWeight(0.12, toe: 0.06), 0.6)
        XCTAssertLessThan(PhysicalFilm.liftWeight(0.01, toe: 0.06), 0.1)
        // at its strongest the lift still brightens steadily: if it bent back, soft edges against a sky would show contour lines
        let most = try XCTUnwrap(PhysicalFilm.load("gold200")?.c.midLiftMax)
        let lifted = stride(from: 0.02, through: 1, by: 0.01).map { $0 * pow(most, PhysicalFilm.liftWeight($0, toe: 0.06)) }
        XCTAssertTrue(zip(lifted, lifted.dropFirst()).allSatisfy { $0 < $1 })
    }

    /// The slider is the grain's real strength up to 1.5, and still reaches the pushed look at the top.
    func testGrainSliderStaysRealUntilTheTop() {
        for s in [0, 0.5, 1, 1.25, 1.5] { XCTAssertEqual(FilmPipeline.physicalGrain(slider: s), s, accuracy: 1e-9) }
        XCTAssertEqual(FilmPipeline.physicalGrain(slider: 2), 4, accuracy: 1e-9)
    }

    /// A dim scene can't push a high grain setting past 4x real grain, and the grain's colour stops growing at 2x.
    func testStrongGrainStopsGrowing() throws {
        let k = try film.c
        XCTAssertEqual(k.grainStrength(asked: 1, underexposure: 0), 1, accuracy: 1e-9)
        XCTAssertEqual(k.grainStrength(asked: 1, underexposure: 2), 2, accuracy: 1e-9)
        XCTAssertEqual(k.grainStrength(asked: 4, underexposure: 2), 4, accuracy: 1e-9)
        XCTAssertEqual(k.grainStrength(asked: 6, underexposure: 2), 6, accuracy: 1e-9)
        XCTAssertEqual(k.grainColourKept(2), 1, accuracy: 1e-9)
        XCTAssertEqual(k.grainColourKept(4), 0.5, accuracy: 1e-9)
    }

    /// No stretch of grain comes back elsewhere in the photo, and it keeps its strength across the joins.
    func testGrainNeverRepeats() {
        var r = SystemRandomNumberGenerator()
        let n = 640, w = 1500, h = 700
        let swatch = (0..<(n * n)).map { _ in SIMD4<Float>(repeating: Float.random(in: -1.7320508...1.7320508, using: &r)) }
        let d = PhysicalFilm.quilt(swatch, side: n, width: w, height: h, seed: 7)
        XCTAssertEqual(d, PhysicalFilm.quilt(swatch, side: n, width: w, height: h, seed: 7))
        XCTAssertNotEqual(d, PhysicalFilm.quilt(swatch, side: n, width: w, height: h, seed: 8))
        let g = stride(from: 0, to: d.count, by: 4).map { (Float(d[$0]) - 128) / 32 }
        // strength column by column: joins included
        for x in stride(from: 0, to: w, by: 7) {
            let v = (0..<h).map { g[$0 * w + x] }.reduce(0) { $0 + $1 * $1 } / Float(h)
            XCTAssertEqual(v, 1, accuracy: 0.25, "column \(x)")
        }
        // likeness to itself moved sideways or down, at every distance up to 700 (a tiled texture scores 0.3-1 at its period)
        for s in 8..<700 {
            var across: Float = 0, down: Float = 0, m = 0
            for i in stride(from: 0, to: (h - 1) * w, by: 13) {
                let x = i % w, y = i / w
                if x + s < w { across += g[i] * g[i + s] }
                if y + s < h { down += g[i] * g[i + s * w] }
                m += 1
            }
            XCTAssertLessThan(abs(across) / Float(m), 0.15, "\(s) across"); XCTAssertLessThan(abs(down) / Float(m), 0.15, "\(s) down")
        }
    }

    /// Daylight: a stopped-down lens, so an edge is crisper than the same scene shot wide open under a lamp or in dim light.
    func testDaylightLensIsSharper() throws {
        let ctx = CIContext(options: [.workingColorSpace: lin]), film = try film, e = CGRect(x: 0, y: 0, width: 256, height: 64)
        func grey(_ v: Double, _ r: CGRect) -> CIImage { CIImage(color: CIColor(red: v, green: v, blue: v, alpha: 1, colorSpace: lin)!).cropped(to: r) }
        let scene = grey(0.5, CGRect(x: 128, y: 0, width: 128, height: 64)).composited(over: grey(0.05, e))
        func slope(under: Double, daylight: Double) -> Float {
            let out = film.develop(scene, micronsPerPixel: 9, grain: 0, seed: 1, context: ctx, labCorrection: false, autoLevel: false,
                                   underexposure: under, daylight: daylight)
            var px = [Float](repeating: 0, count: 256 * 4)
            ctx.render(out, toBitmap: &px, rowBytes: 256 * 16, bounds: CGRect(x: 0, y: 32, width: 256, height: 1), format: .RGBAf, colorSpace: lin)
            let g = (0..<256).map { px[$0 * 4 + 1] }
            return (100..<156).map { g[$0 + 1] - g[$0] }.max()! / (g[250] - g[5])
        }
        let sun = slope(under: 0, daylight: 1), lamp = slope(under: 0, daylight: 0), dim = slope(under: 1, daylight: 1)
        XCTAssertGreaterThan(sun, lamp * 1.15); XCTAssertGreaterThan(sun, dim * 1.1)
    }

    func testLabCorrectionLeavesNeutralsAlone() throws {
        let f = try film.labFiltration(logH: Array(repeating: [Float(-1.14), -1.14, -1.14, 1], count: 400).flatMap { $0 }, count: 400)
        for v in f { XCTAssertEqual(v, 0, accuracy: 0.001) }
    }

    /// The print runs evenly to the frame's edge: no dark outermost pixel with a bright line beside it.
    func testNoLineAtTheEdge() throws {
        let e = CGRect(x: 0, y: 0, width: 400, height: 300)
        let ctx = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!])
        let grey = CIImage(color: CIColor(red: 0.18, green: 0.18, blue: 0.18, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)!).cropped(to: e)
        let out = try film.develop(grey, micronsPerPixel: 9, grain: 0, seed: 1, context: ctx, autoLevel: false)
        var px = [Float](repeating: 0, count: 400 * 300 * 4)
        ctx.render(out, toBitmap: &px, rowBytes: 400 * 16, bounds: e, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        func green(_ x: Int, _ y: Int) -> Float { px[(y * 400 + x) * 4 + 1] }
        for i in 0..<4 {
            for v in [green(i, 150), green(399 - i, 150), green(200, i), green(200, 299 - i)] {
                XCTAssertEqual(v, green(200, 150), accuracy: 0.01, "\(i) px from the edge")
            }
        }
    }

    /// Warm shadows lose their brown toward black, as real Gold 200 scans do; mid-tones, cool shadows, greys and
    /// brightness are left alone.
    func testWarmShadowsGoNeutral() throws {
        let keep = try XCTUnwrap(film.c.shadowWarmth)
        let n = 33, plain = PhysicalFilm.liftCube(1), fixed = PhysicalFilm.liftCube(1, shadowWarmth: keep)
        func at(_ d: Data, _ r: Int, _ g: Int, _ b: Int) -> [Double] {
            d.withUnsafeBytes { p in (0..<3).map { Double(p.bindMemory(to: Float.self)[((b * n + g) * n + r) * 4 + $0]) } }
        }
        func warmth(_ v: [Double]) -> Double { v[0] - v[2] }
        XCTAssertLessThan(warmth(at(fixed, 6, 4, 2)), 0.75 * warmth(at(plain, 6, 4, 2)), "dark brown fades")
        XCTAssertGreaterThan(warmth(at(fixed, 6, 4, 2)), 0, "but never turns blue")
        for (r, g, b) in [(22, 18, 13), (2, 4, 6), (4, 4, 4), (0, 0, 0)] {
            for (x, y) in zip(at(fixed, r, g, b), at(plain, r, g, b)) { XCTAssertEqual(x, y, accuracy: 0.002, "\(r) \(g) \(b)") }
        }
    }

    func testPhysicalStockIsListed() {
        XCTAssertNotNil(FilmStock.builtIn(id: "gold-physical")?.physical)
    }
}

extension PhysicalFilmTests {
    /// A camera frame with a few non-finite pixels mustn't crash the lab correction (it did on the phone).
    func testLabCorrectionIgnoresNonFinitePixels() throws {
        var px: [Float] = Array(repeating: [Float(-1.0), -1.2, -1.1, 1], count: 400).flatMap { $0 }
        px[0] = .nan; px[5] = .infinity; px[10] = -.infinity
        let f = try film.labFiltration(logH: px, count: 400)
        XCTAssertTrue(f.allSatisfy(\.isFinite))
    }
}
