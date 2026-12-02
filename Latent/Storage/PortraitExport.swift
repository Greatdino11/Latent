import AVFoundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers

/// Writes a print as a HEIC that the Photos app treats as a Portrait: the capture's own depth (disparity), its
/// portrait matte and its camera metadata travel with the film print, and the Exif marks it a portrait the way
/// the Camera app does. Photos then offers its Portrait controls (blur strength, focus point, lighting) on it.
/// The print must be unblurred (Photos applies the blur) and cover the same view as the capture.
enum PortraitExport {
    /// Exif CustomRendered value Apple's Camera writes for Portrait photos.
    static let portraitRendered = 8
    /// Apple camera-data keys: the photo's own unique ID, and its content ID (also pairs a Live Photo's video).
    static let imageUniqueID = "21", contentID = "17"

    /// Photos won't offer re-focusing on a cropped portrait, so Latent sends the whole frame; `crop` is kept for
    /// prints that must match a crop anyway. `crop`: the part of the (upright) capture the print shows, as fractions of its width and height in Core Image
    /// coordinates (origin bottom left); the depth map is cut the same way. nil when the capture has no depth, or
    /// the print still doesn't match the depth map's shape.
    static func heic(print: CGImage, capture: Data, crop: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1),
                     makerApple extra: [String: Any] = [:], portraitSettings: Bool = true, quality: Double = 0.92) -> Data? {
        guard let src = CGImageSourceCreateWithData(capture as CFData, nil),
              var props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any] else { return nil }
        let orientation = CGImagePropertyOrientation(rawValue: (props[kCGImagePropertyOrientation as String] as? UInt32) ?? 1) ?? .up

        var depthType = kCGImageAuxiliaryDataTypeDisparity
        guard let depthInfo = (CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDisparity)
                ?? { depthType = kCGImageAuxiliaryDataTypeDepth; return CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeDepth) }())
                as? [AnyHashable: Any],
              let upright = try? AVDepthData(fromDictionaryRepresentation: depthInfo).applyingExifOrientation(orientation),
              let depth = cropped(upright, to: crop) else { return nil }

        // The depth map must cover the same view as the print (same shape), or Photos blurs the wrong things.
        let map = depth.depthDataMap
        let dw = Double(CVPixelBufferGetWidth(map)), dh = Double(CVPixelBufferGetHeight(map))
        guard abs(dw / dh - Double(print.width) / Double(print.height)) < 0.02 else { return nil }

        // The print is upright: drop the sensor orientation, and size and colour come from the new pixels.
        props[kCGImagePropertyOrientation as String] = 1
        if var tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            props[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        for k in [kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight, kCGImagePropertyDepth, kCGImagePropertyProfileName,
                  kCGImagePropertyColorModel] { props[k as String] = nil }
        // Apple's camera data, with a fresh image ID and content ID of its own (MakerApple 21 and 17), as the
        // Camera app gives every photo. Photos only offers to re-focus a portrait that has them, and two photos
        // sharing an ID won't re-focus either, so they're new for every copy.
        var maker = props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any] ?? [:]
        maker[Self.imageUniqueID] = UUID().uuidString
        maker[Self.contentID] = UUID().uuidString
        maker.merge(extra) { $1 }
        props[kCGImagePropertyMakerAppleDictionary as String] = maker
        var exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
        exif[kCGImagePropertyExifCustomRendered as String] = portraitRendered
        exif[kCGImagePropertyExifPixelXDimension as String] = print.width
        exif[kCGImagePropertyExifPixelYDimension as String] = print.height
        props[kCGImagePropertyExifDictionary as String] = exif
        props[kCGImageDestinationLossyCompressionQuality as String] = quality

        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.heic.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, print, props as CFDictionary)
        var t: NSString?
        if var dict = depth.dictionaryRepresentation(forAuxiliaryDataType: &t) {
            if portraitSettings {
                dict[kCGImageAuxiliaryDataInfoMetadata] = withPortraitSettings(dict[kCGImageAuxiliaryDataInfoMetadata], from: depthInfo)
            }
            CGImageDestinationAddAuxiliaryDataInfo(dest, (t as CFString?) ?? depthType, dict as CFDictionary)
        }
        // The person matte only lines up when nothing was cropped.
        if crop == CGRect(x: 0, y: 0, width: 1, height: 1),
           let matteInfo = CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypePortraitEffectsMatte) as? [AnyHashable: Any],
           let matte = try? AVPortraitEffectsMatte(fromDictionaryRepresentation: matteInfo).applyingExifOrientation(orientation) {
            var mt: NSString?
            if let dict = matte.dictionaryRepresentation(forAuxiliaryDataType: &mt) {
                CGImageDestinationAddAuxiliaryDataInfo(dest, (mt as CFString?) ?? kCGImageAuxiliaryDataTypePortraitEffectsMatte, dict as CFDictionary)
            }
        }
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// Namespaces of the Camera's Portrait settings stored with the depth map: the blur rendering parameters
    /// (focus, aperture) and the lighting strength. Photos needs them to offer its Portrait editing (focus point,
    /// depth control); AVDepthData doesn't carry them, so they're copied across from the capture.
    static let portraitNamespaces = ["http://ns.apple.com/depthBlurEffect/1.0/", "http://ns.apple.com/portraitLightingEffect/2.0/"]

    static func withPortraitSettings(_ metadata: Any?, from captureInfo: [AnyHashable: Any]) -> Any? {
        guard let source = captureInfo[kCGImageAuxiliaryDataInfoMetadata] else { return metadata }
        let sourceMeta = source as! CGImageMetadata
        let out: CGMutableImageMetadata = metadata.map { CGImageMetadataCreateMutableCopy($0 as! CGImageMetadata)! } ?? CGImageMetadataCreateMutable()
        guard let tags = CGImageMetadataCopyTags(sourceMeta) as? [CGImageMetadataTag] else { return out }
        for tag in tags {
            guard let ns = CGImageMetadataTagCopyNamespace(tag) as String?, portraitNamespaces.contains(ns),
                  let prefix = CGImageMetadataTagCopyPrefix(tag), let name = CGImageMetadataTagCopyName(tag) else { continue }
            CGImageMetadataRegisterNamespaceForPrefix(out, ns as CFString, prefix, nil)
            CGImageMetadataSetTagWithPath(out, nil, "\(prefix as String):\(name as String)" as CFString, tag)
        }
        return out
    }

    /// The depth map cut down to `crop` (fractions, origin bottom left), kept in its original disparity/depth format.
    static func cropped(_ depth: AVDepthData, to crop: CGRect) -> AVDepthData? {
        if crop == CGRect(x: 0, y: 0, width: 1, height: 1) { return depth }
        let isDisparity = [kCVPixelFormatType_DisparityFloat16, kCVPixelFormatType_DisparityFloat32].contains(depth.depthDataType)
        let floats = depth.converting(toDepthDataType: isDisparity ? kCVPixelFormatType_DisparityFloat32 : kCVPixelFormatType_DepthFloat32)
        let src = floats.depthDataMap
        let w = CVPixelBufferGetWidth(src), h = CVPixelBufferGetHeight(src)
        // Rows in the buffer run top to bottom; the crop's origin is the bottom.
        let x0 = Int((crop.minX * CGFloat(w)).rounded()), x1 = Int((crop.maxX * CGFloat(w)).rounded())
        let top = Int(((1 - crop.maxY) * CGFloat(h)).rounded()), bottom = Int(((1 - crop.minY) * CGFloat(h)).rounded())
        let cw = min(w, x1) - max(0, x0), ch = min(h, bottom) - max(0, top)
        guard cw > 1, ch > 1 else { return nil }
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, cw, ch, CVPixelBufferGetPixelFormatType(src), nil, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(src, .readOnly); CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(src, .readOnly); CVPixelBufferUnlockBaseAddress(out, []) }
        guard let sb = CVPixelBufferGetBaseAddress(src), let ob = CVPixelBufferGetBaseAddress(out) else { return nil }
        let srow = CVPixelBufferGetBytesPerRow(src), orow = CVPixelBufferGetBytesPerRow(out)
        for y in 0..<ch {
            memcpy(ob + y * orow, sb + (top + y) * srow + max(0, x0) * 4, cw * 4)
        }
        guard let replaced = try? floats.replacingDepthDataMap(with: out) else { return nil }
        return replaced.converting(toDepthDataType: depth.depthDataType)
    }
}
