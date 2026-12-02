import Foundation

/// A just-enough HEIF (HEIC) reader and writer: items, their data, properties and references. Used to add images and
/// metadata items Apple's ImageIO can't write (the Photographic Styles package), by grafting them onto a HEIC that
/// ImageIO did write. Writes a fresh file: ftyp, meta (with a rebuilt iinf/iref/iprp/iloc) and one mdat.
struct HEIFFile {
    struct Item {
        var type: String
        var infe: Data          // the raw infe box (version 2: 16-bit id at offset 12)
        var data: Data
        var properties: [(essential: Bool, index: Int)]   // 1-based into `properties`
    }
    struct Reference { var type: String; var from: Int; var to: [Int] }

    enum Failure: Error { case malformed(String) }

    private(set) var ftyp: Data
    private var metaChildren: [(type: String, raw: Data)]
    var items: [Int: Item] = [:]
    var references: [Reference] = []
    var properties: [Data] = []
    private var irefVersion: UInt8 = 0

    var primary: Int {
        guard let pitm = metaChildren.first(where: { $0.type == "pitm" })?.raw else { return 0 }
        return pitm[pitm.startIndex] == 0 ? Int(pitm.u16(12)) : Int(pitm.u32(12))
    }

    /// The tiles of a grid item (its `dimg` references), in order.
    func tiles(of item: Int) -> [Int] { references.first { $0.type == "dimg" && $0.from == item }?.to ?? [] }

    func property(_ type: String, of item: Int) -> Int? {
        items[item]?.properties.map(\.index).first { properties[$0 - 1].boxType == type }
    }

    init(_ data: Data) throws {
        let b = Data(data)   // zero-based indices
        var ftyp: Data?, children: [(String, Data)] = []
        var loc: [Int: (method: Int, extents: [(Int, Int)])] = [:]
        var idat = Data(), infos: [Int: (String, Data)] = [:], assoc: [Int: [(Bool, Int)]] = [:]
        for (t, s, ps, e) in Self.boxes(b, 0, b.count) {
            if t == "ftyp" { ftyp = b[s..<e] }
            guard t == "meta" else { continue }
            for (t2, s2, ps2, e2) in Self.boxes(b, ps + 4, e) {
                children.append((t2, b[s2..<e2]))
                let p = Data(b[ps2..<e2])
                switch t2 {
                case "iloc": loc = try Self.parseIloc(p)
                case "idat": idat = p
                case "iinf":
                    let v = p[0]; let start = 4 + (v == 0 ? 2 : 4)
                    for (_, s3, ps3, e3) in Self.boxes(p, start, p.count) {
                        guard p[ps3] >= 2 else { throw Failure.malformed("infe version \(p[ps3])") }
                        let wide = p[ps3] == 3
                        let id = wide ? Int(p.u32(ps3 + 4)) : Int(p.u16(ps3 + 4))
                        let typeAt = ps3 + 4 + (wide ? 4 : 2) + 2
                        infos[id] = (String(decoding: p[typeAt..<typeAt + 4], as: UTF8.self), Data(p[s3..<e3]))
                    }
                case "iref":
                    irefVersion = p[0]; let n = p[0] == 0 ? 2 : 4
                    for (t3, _, ps3, e3) in Self.boxes(p, 4, p.count) {
                        var q = ps3
                        let from = n == 2 ? Int(p.u16(q)) : Int(p.u32(q)); q += n
                        let count = Int(p.u16(q)); q += 2
                        let to = (0..<count).map { i in n == 2 ? Int(p.u16(q + i * 2)) : Int(p.u32(q + i * 4)) }
                        references.append(Reference(type: t3, from: from, to: to))
                        _ = e3
                    }
                case "iprp":
                    for (t3, _, ps3, e3) in Self.boxes(p, 0, p.count) {
                        if t3 == "ipco" { properties = Self.boxes(p, ps3, e3).map { Data(p[$0.1..<$0.3]) } }
                        if t3 == "ipma" {
                            let v = p[ps3], flags = p[ps3 + 3]; var q = ps3 + 4
                            let n = Int(p.u32(q)); q += 4
                            for _ in 0..<n {
                                let id: Int
                                if v < 1 { id = Int(p.u16(q)); q += 2 } else { id = Int(p.u32(q)); q += 4 }
                                let c = Int(p[q]); q += 1
                                var list: [(Bool, Int)] = []
                                for _ in 0..<c {
                                    if flags & 1 != 0 { let x = p.u16(q); q += 2; list.append((x >> 15 == 1, Int(x & 0x7fff))) }
                                    else { let x = p[q]; q += 1; list.append((x >> 7 == 1, Int(x & 0x7f))) }
                                }
                                assoc[id] = list
                            }
                        }
                    }
                default: break
                }
            }
        }
        guard let ftyp else { throw Failure.malformed("no ftyp") }
        self.ftyp = Data(ftyp); metaChildren = children
        for (id, (type, infe)) in infos {
            guard let l = loc[id] else { continue }
            var d = Data()
            for (o, n) in l.extents {
                let src = l.method == 1 ? idat : b
                guard o >= 0, o + n <= src.count else { throw Failure.malformed("extent out of range") }
                d.append(src[o..<o + n])
            }
            items[id] = Item(type: type, infe: infe, data: d, properties: assoc[id]?.map { ($0.0, $0.1) } ?? [])
        }
    }

    // MARK: editing

    /// Index of an identical property, appending it if new.
    mutating func propertyIndex(_ raw: Data) -> Int {
        if let i = properties.firstIndex(of: raw) { return i + 1 }
        properties.append(raw); return properties.count
    }

    /// Copies `root` (and its grid tiles) from `other` as a new item; returns its id here.
    @discardableResult
    mutating func copyItem(_ root: Int, from other: HEIFFile, extraProperties: [Data] = []) -> Int {
        var next = (items.keys.max() ?? 0) + 1
        func add(_ id: Int, _ extra: [Data]) -> Int {
            let it = other.items[id]!
            let new = next; next += 1
            var props = it.properties.map { (essential: $0.essential, index: propertyIndex(other.properties[$0.index - 1])) }
            props += extra.map { (essential: true, index: propertyIndex($0)) }
            items[new] = Item(type: it.type, infe: Self.infe(it.infe, id: new), data: it.data, properties: props)
            return new
        }
        let new = add(root, extraProperties)
        next = max(next, new + 1)
        let tiles = other.tiles(of: root).map { add($0, []) }
        if !tiles.isEmpty { references.append(Reference(type: "dimg", from: new, to: tiles)) }
        return new
    }

    /// Replaces an item's `irot` with the primary image's (or removes it when the primary has none), so grafted
    /// auxiliary images turn with the photo.
    mutating func matchRotation(of item: Int) {
        let rot = property("irot", of: primary)
        guard var it = items[item] else { return }
        it.properties = it.properties.compactMap { p in
            guard properties[p.index - 1].boxType == "irot" else { return p }
            return rot.map { (essential: p.essential, index: $0) }
        }
        items[item] = it
    }

    // MARK: writing

    func write() throws -> Data {
        let ids = items.keys.sorted()
        guard (ids.last ?? 0) < 0x10000 else { throw Failure.malformed("too many items") }
        var iinf = Data([0, 0, 0, 0]); iinf.appendU16(ids.count)
        for id in ids { iinf.append(items[id]!.infe) }
        let n = irefVersion == 0 ? 2 : 4
        var irefBody = Data([irefVersion, 0, 0, 0])
        for r in references where items[r.from] != nil {
            var p = Data(); n == 2 ? p.appendU16(r.from) : p.appendU32(r.from)
            let to = r.to.filter { items[$0] != nil }
            p.appendU16(to.count); for x in to { n == 2 ? p.appendU16(x) : p.appendU32(x) }
            irefBody.append(Self.box(r.type, p))
        }
        var ipma = Data([0, 0, 0, 1]); ipma.appendU32(ids.count)
        for id in ids {
            let ps = items[id]!.properties
            ipma.appendU16(id); ipma.append(UInt8(ps.count))
            for p in ps { ipma.appendU16((p.essential ? 0x8000 : 0) | p.index) }
        }
        let iprp = Self.box("iprp", Self.box("ipco", properties.reduce(Data(), +)) + Self.box("ipma", ipma))
        func meta(mdatStart: Int) -> Data {
            var body = Data([1, 0, 0, 0, 0x44, 0x00]); body.appendU16(ids.count)
            var offset = mdatStart
            for id in ids {
                let len = items[id]!.data.count
                body.appendU16(id); body.appendU16(0); body.appendU16(0); body.appendU16(1)
                body.appendU32(offset); body.appendU32(len); offset += len
            }
            var kids = Data()
            for (t, raw) in metaChildren {
                switch t {
                case "iinf": kids.append(Self.box("iinf", iinf))
                case "iref": kids.append(Self.box("iref", irefBody))
                case "iprp": kids.append(iprp)
                case "iloc": kids.append(Self.box("iloc", body))
                case "idat": continue
                default: kids.append(raw)
                }
            }
            if !metaChildren.contains(where: { $0.type == "iref" }) { kids.append(Self.box("iref", irefBody)) }
            return Self.box("meta", Data([0, 0, 0, 0]) + kids)
        }
        let probe = meta(mdatStart: 0)
        let header = ftyp.count + probe.count + 8
        let mdatBody = ids.reduce(into: Data()) { $0.append(items[$1]!.data) }
        guard header + mdatBody.count < Int(UInt32.max) else { throw Failure.malformed("too big") }
        return ftyp + meta(mdatStart: header) + Self.box("mdat", mdatBody)
    }

    // MARK: box helpers

    static func box(_ type: String, _ payload: Data) -> Data {
        var d = Data(); d.appendU32(8 + payload.count); d.append(contentsOf: Array(type.utf8)); d.append(payload); return d
    }

    /// An auxC property naming an auxiliary image's type.
    static func auxC(_ urn: String) -> Data { box("auxC", Data([0, 0, 0, 0]) + Data(urn.utf8) + Data([0])) }

    /// A version-2 infe for `id` with the same type, name and content (converting a version-3 one).
    private static func infe(_ raw: Data, id: Int) -> Data {
        let r = Data(raw)
        let v = r[8]
        let rest = v == 3 ? r[16...] : r[14...]   // after the id: protection index, type, name …
        var body = Data([2, 0, 0, 0]); body.appendU16(id); body.append(rest)
        return box("infe", body)
    }

    private static func boxes(_ b: Data, _ start: Int, _ end: Int) -> [(String, Int, Int, Int)] {
        var out: [(String, Int, Int, Int)] = []; var o = start
        while o + 8 <= end {
            var size = Int(b.u32(o)); var h = 8
            if size == 1 { size = Int(b.u64(o + 8)); h = 16 }
            if size == 0 { size = end - o }
            guard size >= h, o + size <= end else { break }
            out.append((String(decoding: b[o + 4..<o + 8], as: UTF8.self), o, o + h, o + size))
            o += size
        }
        return out
    }

    private static func parseIloc(_ p: Data) throws -> [Int: (method: Int, extents: [(Int, Int)])] {
        let v = p[0]; var q = 4
        let offSize = Int(p[q] >> 4), lenSize = Int(p[q] & 15), baseSize = Int(p[q + 1] >> 4)
        let idxSize = v == 1 || v == 2 ? Int(p[q + 1] & 15) : 0; q += 2
        func read(_ n: Int) -> Int { var x = 0; for i in 0..<n { x = x << 8 | Int(p[q + i]) }; q += n; return x }
        let count = read(v < 2 ? 2 : 4)
        var out: [Int: (Int, [(Int, Int)])] = [:]
        for _ in 0..<count {
            let id = read(v < 2 ? 2 : 4)
            var method = 0
            if v == 1 || v == 2 { method = read(2) & 15 }
            _ = read(2)
            let base = read(baseSize)
            let ec = read(2); var ext: [(Int, Int)] = []
            for _ in 0..<ec {
                if idxSize > 0 { _ = read(idxSize) }
                let o = read(offSize), l = read(lenSize)
                ext.append((base + o, l))
            }
            out[id] = (method, ext)
        }
        return out
    }
}

private extension Data {
    func u16(_ o: Int) -> UInt16 { UInt16(self[startIndex + o]) << 8 | UInt16(self[startIndex + o + 1]) }
    func u32(_ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 << 8 | UInt32(self[startIndex + o + $1]) } }
    func u64(_ o: Int) -> UInt64 { (0..<8).reduce(0) { $0 << 8 | UInt64(self[startIndex + o + $1]) } }
    var boxType: String { count >= 8 ? String(decoding: self[(startIndex + 4)..<(startIndex + 8)], as: UTF8.self) : "" }
    mutating func appendU16(_ v: Int) { append(UInt8((v >> 8) & 0xff)); append(UInt8(v & 0xff)) }
    mutating func appendU32(_ v: Int) { for s in [24, 16, 8, 0] { append(UInt8((v >> s) & 0xff)) } }
}
