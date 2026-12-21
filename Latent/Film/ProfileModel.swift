import Foundation

/// A digital camera colour profile, fitted from the maker's published data (tools/film/profile_bake.py): a tone
/// curve per channel along the neutral axis, then a colour table that turns, scales and lightens each hue at each
/// lightness (in OKLab). Input and output are BT.709 (sRGB primaries) linear light, grey card = 0.18.
struct ProfileModel: Decodable {
    let stops: [Double]          // scene stops from 18% grey, evenly spaced
    let curve: [[Double]]        // per stop: linear output for R, G, B
    let hues: Int, levels: Int
    let table: [[[Double]]]      // [lightness level][hue] -> [hue turn (radians), chroma gain, lightness shift]

    static func load(_ name: String, bundle: Bundle = .main) -> ProfileModel? {
        cache.withLock { cache in
            if let m = cache[name] { return m }
            guard let url = bundle.url(forResource: name, withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let m = try? JSONDecoder().decode(ProfileModel.self, from: data),
                  m.stops.count > 1, m.curve.count == m.stops.count, m.table.count == m.levels,
                  m.table.allSatisfy({ $0.count == m.hues }) else { return nil }
            cache[name] = m
            return m
        }
    }
    private static let cache = Locked<[String: ProfileModel]>([:])

    /// Scene-linear light through the profile, to linear output.
    func apply(_ c: RGB) -> RGB {
        let toned = RGB(tone(c.x, 0), tone(c.y, 1), tone(c.z, 2))
        return Self.fromOklab(correct(Self.oklab(toned)))
    }

    private func tone(_ x: Double, _ k: Int) -> Double {
        let s = log2(max(x, 1e-6) / 0.18)
        let step = stops[1] - stops[0]
        let t = min(Double(stops.count - 1), max(0, (s - stops[0]) / step))
        let i = min(stops.count - 2, Int(t)), f = t - Double(i)
        return curve[i][k] * (1 - f) + curve[i + 1][k] * f
    }

    private func correct(_ lab: RGB) -> RGB {
        let L = lab.x, C = (lab.y * lab.y + lab.z * lab.z).squareRoot(), h = atan2(lab.z, lab.y)
        guard C > 1e-6 else { return lab }
        var u = (h < 0 ? h + 2 * .pi : h) / (2 * .pi) * Double(hues) - 0.5
        if u < 0 { u += Double(hues) }
        let v = min(Double(levels - 1), max(0, L * Double(levels) - 0.5))
        let h0 = Int(u.rounded(.down)), fu = u - Double(h0)
        let l0 = min(levels - 2, Int(v)), fv = v - Double(l0)
        func g(_ l: Int, _ hh: Int, _ k: Int) -> Double { table[l][hh % hues][k] }
        func at(_ k: Int) -> Double {
            (1 - fv) * ((1 - fu) * g(l0, h0, k) + fu * g(l0, h0 + 1, k)) + fv * ((1 - fu) * g(l0 + 1, h0, k) + fu * g(l0 + 1, h0 + 1, k))
        }
        let w = min(1, C / 0.02)                                  // greys keep the tone curve's own colour
        let h2 = h + at(0) * w, C2 = C * (1 + (at(1) - 1) * w), L2 = L + at(2) * w
        return RGB(L2, C2 * cos(h2), C2 * sin(h2))
    }

    static func oklab(_ c: RGB) -> RGB {
        let l = cbrt(max(0, 0.4122214708 * c.x + 0.5363325363 * c.y + 0.0514459929 * c.z))
        let m = cbrt(max(0, 0.2119034982 * c.x + 0.6806995451 * c.y + 0.1073969566 * c.z))
        let s = cbrt(max(0, 0.0883024619 * c.x + 0.2817188376 * c.y + 0.6299787005 * c.z))
        return RGB(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                   1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                   0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
    }

    static func fromOklab(_ c: RGB) -> RGB {
        let l = c.x + 0.3963377774 * c.y + 0.2158037573 * c.z
        let m = c.x - 0.1055613458 * c.y - 0.0638541728 * c.z
        let s = c.x - 0.0894841775 * c.y - 1.2914855480 * c.z
        let (l3, m3, s3) = (l * l * l, m * m * m, s * s * s)
        return RGB(max(0, 4.0767416621 * l3 - 3.3077115913 * m3 + 0.2309699292 * s3),
                   max(0, -1.2684380046 * l3 + 2.6097574011 * m3 - 0.3413193965 * s3),
                   max(0, -0.0041960863 * l3 - 0.7034186147 * m3 + 1.7076127010 * s3))
    }
}
