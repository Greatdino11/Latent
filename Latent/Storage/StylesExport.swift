import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes a print's Photos copy editable with Photographic Styles in the Photos app, on any iPhone — the way No
/// Fusion does it. Photos offers Styles on a photo that carries Apple's Styles package (worked out by testing files
/// in Photos):
/// - Apple camera-data entries 84 and 101, which mark the photo as captured with Styles (the switch: without them
///   Photos offers nothing);
/// - a linear thumbnail (1024 px, linear Display P3, 10-bit): the image Photos restyles from;
/// - a style delta map, 13 semantic masks and the Styles settings. Latent's are a fixed template
///   (`StylesTemplate.heif`): a flat delta map, empty masks and the Standard style, which Photos accepts for any
///   picture — restyling still looks right because it works from the thumbnail.
enum StylesExport {
    /// Apple camera-data (MakerApple) entries that mark a Styles capture.
    static let makerApple: [String: Any] = [
        "84": ["0": 1, "1": 0, "2": 0, "3": 1, "4": 1, "5": 1, "6": 4, "7": 0, "8": 1, "9": 1, "10": 0, "11": false, "12": 1],
        "101": ["0": 0, "1": 0, "2": 0, "3": 1],
    ]
    static let linearThumbnailURN = "tag:apple.com,2023:photo:aux:linearthumbnail"
    static let thumbnailLongSide: CGFloat = 1024

    /// Where the template is read from (the app bundle; tests can point elsewhere before first use).
    nonisolated(unsafe) static var templateURL = Bundle.main.url(forResource: "StylesTemplate", withExtension: "heif")
    private static let template: HEIFFile? = {
        guard let url = templateURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? HEIFFile(data)
    }()

    /// A HEIC of `print` (upright) with the capture's metadata, ready for Styles in Photos. nil if it can't be made.
    static func heic(print: CGImage, metadata: [String: Any], context: CIContext, quality: Double = 0.92) -> Data? {
        var props = metadata
        props[kCGImagePropertyOrientation as String] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            props[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        for k in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth, kCGImagePropertyProfileName,
                  kCGImagePropertyColorModel] { props[k as String] = nil }
        var maker = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] ?? [:]
        maker.merge(makerApple) { $1 }
        maker[PortraitExport.imageUniqueID] = UUID().uuidString
        maker[PortraitExport.contentID] = UUID().uuidString
        props[kCGImagePropertyMakerAppleDictionary as String] = maker
        props[kCGImageDestinationLossyCompressionQuality as String] = quality
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, print, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return attach(to: out as Data, print: print, context: context)
    }

    /// Adds the Styles package to a HEIC of `print` whose metadata already has `makerApple` (and its own IDs).
    static func attach(to heic: Data, print: CGImage, context: CIContext) -> Data? {
        guard let template, var file = try? HEIFFile(heic),
              let thumb = linearThumbnail(print, context: context), let thumbFile = try? HEIFFile(thumb) else { return nil }
        let primary = file.primary
        // The linear thumbnail, labelled as such.
        let lin = file.copyItem(thumbFile.primary, from: thumbFile, extraProperties: [HEIFFile.auxC(linearThumbnailURN)])
        file.matchRotation(of: lin)
        file.references.append(.init(type: "auxl", from: lin, to: [primary]))
        // The template: delta map, masks (each with its little XMP) and the Styles settings.
        var map: [Int: Int] = [:]
        let tiles = Set(template.items.keys.flatMap { template.tiles(of: $0) })
        for id in template.items.keys.sorted() where !tiles.contains(id) {
            map[id] = file.copyItem(id, from: template)
        }
        for r in template.references where r.type != "dimg" {
            guard let from = map[r.from] else { continue }
            // Images attach to the photo; a mask's XMP describes its mask; the settings describe the photo.
            let to: [Int] = r.type == "auxl" || r.to == [template.primary] ? [primary] : r.to.compactMap { map[$0] }
            file.references.append(.init(type: r.type, from: from, to: to.isEmpty ? [primary] : to))
        }
        for (_, new) in map { file.matchRotation(of: new) }
        return try? file.write()
    }

    /// The print at 1024 px on its long side, in linear Display P3, as a 10-bit HEIF.
    static func linearThumbnail(_ print: CGImage, context: CIContext) -> Data? {
        let w = CGFloat(print.width), h = CGFloat(print.height)
        let k = thumbnailLongSide / max(w, h)
        let tw = (w * k / 2).rounded() * 2, th = (h * k / 2).rounded() * 2
        let small = CIImage(cgImage: print)
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: (tw / w) / (th / h)])
            .cropped(to: CGRect(x: 0, y: 0, width: tw, height: th))
        guard let space = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) else { return nil }
        return try? context.heif10Representation(of: small, colorSpace: space, options: [:])
    }
}
