// アイコン画像を毎回コードから生成し、バイナリ素材をリポジトリに置かないようにする
import AppKit

let outputDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let sizes = [16, 32, 128, 256, 512]
let cornerRadiusRatio = 0.225
let marginRatio = 0.1
let symbolRatio = 0.5

func render(pixels: Int) -> Data {
    let side = CGFloat(pixels)
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                  bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let margin = side * marginRatio
    let tile = NSRect(x: margin, y: margin, width: side - margin * 2, height: side - margin * 2)
    let path = NSBezierPath(roundedRect: tile, xRadius: tile.width * cornerRadiusRatio, yRadius: tile.width * cornerRadiusRatio)
    NSGradient(starting: NSColor(red: 0.20, green: 0.42, blue: 0.95, alpha: 1),
               ending: NSColor(red: 0.42, green: 0.22, blue: 0.85, alpha: 1))!.draw(in: path, angle: -90)
    let configuration = NSImage.SymbolConfiguration(pointSize: tile.width * symbolRatio, weight: .semibold)
        .applying(.init(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: "shippingbox.fill", accessibilityDescription: nil)?.withSymbolConfiguration(configuration) {
        let origin = NSPoint(x: tile.midX - symbol.size.width / 2, y: tile.midY - symbol.size.height / 2)
        symbol.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
    }
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
for size in sizes {
    try render(pixels: size).write(to: outputDirectory.appendingPathComponent("icon_\(size)x\(size).png"))
    try render(pixels: size * 2).write(to: outputDirectory.appendingPathComponent("icon_\(size)x\(size)@2x.png"))
}
