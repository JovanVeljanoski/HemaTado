// Build resource. Use the same vector mark as the connection screen.
func field(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }
var body = Data()
for (kind, side) in [("icp4", 16), ("icp5", 32), ("ic07", 128), ("ic08", 256), ("ic09", 512)] {
    let v = CGFloat(side)
    let b = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: b)
    let transform = NSAffineTransform()
    transform.translateX(by: 0, yBy: v)
    transform.scaleX(by: 1, yBy: -1)
    transform.concat()
    mark(boxAt(0.09 * v, 0.09 * v, 0.82 * v, 0.82 * v))
    NSGraphicsContext.restoreGraphicsState()
    let png = b.representation(using: .png, properties: [:])!
    body += Data(kind.utf8) + field(8 + png.count) + png
}
try (Data("icns".utf8) + field(8 + body.count) + body).write(
    to: URL(fileURLWithPath: "HemaTado.app/Contents/Resources/Icon.icns"))
