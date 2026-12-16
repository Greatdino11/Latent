import Foundation; import CoreGraphics
// Collects every stroked/filled path on a PDF page in page coordinates, following cm/q/Q and form XObjects.
struct State { var ctm = CGAffineTransform.identity }
final class Collector {
  var stack: [State] = [State()]; var cur: [[CGPoint]] = []; var out: [(op: String, lw: CGFloat, pts: [[CGPoint]])] = []
  var lineWidth: CGFloat = 1
  var lw: [CGFloat] = [1]
  func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y).applying(stack.last!.ctm) }
}
let doc = CGPDFDocument(URL(fileURLWithPath: CommandLine.arguments[1]) as CFURL)!
let page = doc.page(at: Int(CommandLine.arguments[2])!)!
let C = Collector()
func pop(_ s: CGPDFScannerRef) -> CGFloat { var v: CGPDFReal = 0; CGPDFScannerPopNumber(s, &v); return v }
func info(_ s: CGPDFScannerRef) -> Collector { C }
let table = CGPDFOperatorTableCreate()!
CGPDFOperatorTableSetCallback(table, "q") { _, _ in C.stack.append(C.stack.last!); C.lw.append(C.lw.last!) }
CGPDFOperatorTableSetCallback(table, "Q") { _, _ in if C.stack.count > 1 { C.stack.removeLast(); C.lw.removeLast() } }
CGPDFOperatorTableSetCallback(table, "w") { s, _ in let w = pop(s); C.lw[C.lw.count-1] = w }
CGPDFOperatorTableSetCallback(table, "cm") { s, _ in
  let f = pop(s), e = pop(s), d = pop(s), c = pop(s), b = pop(s), a = pop(s)
  let m = CGAffineTransform(a: a, b: b, c: c, d: d, tx: e, ty: f)
  C.stack[C.stack.count-1].ctm = m.concatenating(C.stack.last!.ctm) }
CGPDFOperatorTableSetCallback(table, "m") { s, _ in let y = pop(s), x = pop(s); C.cur.append([C.p(x, y)]) }
CGPDFOperatorTableSetCallback(table, "l") { s, _ in let y = pop(s), x = pop(s); if C.cur.isEmpty { C.cur.append([]) }; C.cur[C.cur.count-1].append(C.p(x, y)) }
CGPDFOperatorTableSetCallback(table, "c") { s, _ in let y = pop(s), x = pop(s); _ = pop(s); _ = pop(s); _ = pop(s); _ = pop(s); if C.cur.isEmpty { C.cur.append([]) }; C.cur[C.cur.count-1].append(C.p(x, y)) }
CGPDFOperatorTableSetCallback(table, "v") { s, _ in let y = pop(s), x = pop(s); _ = pop(s); _ = pop(s); C.cur[C.cur.count-1].append(C.p(x, y)) }
CGPDFOperatorTableSetCallback(table, "y") { s, _ in let y = pop(s), x = pop(s); _ = pop(s); _ = pop(s); C.cur[C.cur.count-1].append(C.p(x, y)) }
CGPDFOperatorTableSetCallback(table, "re") { s, _ in let h = pop(s), w = pop(s), y = pop(s), x = pop(s); C.cur.append([C.p(x,y), C.p(x+w,y), C.p(x+w,y+h), C.p(x,y+h), C.p(x,y)]) }
for op in ["S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n"] {
  CGPDFOperatorTableSetCallback(table, op) { _, _ in }
}
// can't capture op name in C callback; register separately
CGPDFOperatorTableSetCallback(table, "S") { _, _ in C.out.append(("S", C.lw.last!, C.cur)); C.cur = [] }
CGPDFOperatorTableSetCallback(table, "s") { _, _ in C.out.append(("S", C.lw.last!, C.cur)); C.cur = [] }
CGPDFOperatorTableSetCallback(table, "f") { _, _ in C.out.append(("f", C.lw.last!, C.cur)); C.cur = [] }
CGPDFOperatorTableSetCallback(table, "f*") { _, _ in C.out.append(("f", C.lw.last!, C.cur)); C.cur = [] }
CGPDFOperatorTableSetCallback(table, "B") { _, _ in C.out.append(("B", C.lw.last!, C.cur)); C.cur = [] }
CGPDFOperatorTableSetCallback(table, "n") { _, _ in C.cur = [] }
var resourcesStack: [CGPDFContentStreamRef] = []
CGPDFOperatorTableSetCallback(table, "Do") { s, _ in
  var name: UnsafePointer<CChar>? = nil; CGPDFScannerPopName(s, &name)
  let cs = CGPDFScannerGetContentStream(s)
  guard let obj = CGPDFContentStreamGetResource(cs, "XObject", name!) else { return }
  var stream: CGPDFStreamRef? = nil; guard CGPDFObjectGetValue(obj, .stream, &stream), let stream else { return }
  let dict = CGPDFStreamGetDictionary(stream)!
  var sub: UnsafePointer<CChar>? = nil; CGPDFDictionaryGetName(dict, "Subtype", &sub)
  guard String(cString: sub!) == "Form" else { return }
  var res: CGPDFDictionaryRef? = nil; CGPDFDictionaryGetDictionary(dict, "Resources", &res)
  var mat: CGPDFArrayRef? = nil
  C.stack.append(C.stack.last!); C.lw.append(C.lw.last!)
  if CGPDFDictionaryGetArray(dict, "Matrix", &mat), let mat {
    var v = [CGPDFReal](repeating: 0, count: 6); for i in 0..<6 { CGPDFArrayGetNumber(mat, i, &v[i]) }
    C.stack[C.stack.count-1].ctm = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(C.stack.last!.ctm)
  }
  let sub2 = CGPDFContentStreamCreateWithStream(stream, res ?? dict, cs)
  let sc = CGPDFScannerCreate(sub2, table, nil); CGPDFScannerScan(sc)
  C.stack.removeLast(); C.lw.removeLast()
}
let cs = CGPDFContentStreamCreateWithPage(page)
let sc = CGPDFScannerCreate(cs, table, nil); CGPDFScannerScan(sc)
print("page", page.getBoxRect(.mediaBox))
var json: [[String: Any]] = []
for (op, lw, subs) in C.out {
  for sp in subs where sp.count >= 2 {
    json.append(["op": op, "lw": lw, "pts": sp.map { [Double($0.x), Double($0.y)] }])
  }
}
let data = try! JSONSerialization.data(withJSONObject: json)
try! data.write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
print("paths", json.count)
