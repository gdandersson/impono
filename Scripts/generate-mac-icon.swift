// Run from the repository root with swift Scripts/generate-mac-icon.swift.
// Draw the Finder artwork independently of the system symbols used by AppKit.
import AppKit

let destination = URL(fileURLWithPath: "Resources/Assets.xcassets/AppIcon.appiconset", isDirectory: true)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height),
           cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func draw(_ context: CGContext, size: Int) {
    // Use a top-left origin and a common grid for every icon representation.
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: CGFloat(size) / 1024, y: -CGFloat(size) / 1024)
    // History's dark surface and solid mintInk, in sRGB.
    context.setFillColor(color(0x13161D))
    context.addPath(rounded(100, 100, 824, 824, 186))
    context.fillPath()
    context.setFillColor(color(0x69EDC7))

    // At small sizes widen the separation between the clip and the board.
    let small = size <= 32
    let inset: CGFloat = small ? 0 : 20
    context.saveGState()
    context.addRect(CGRect(x: 0, y: 0, width: 1024, height: 1024))
    context.addPath(rounded(368 + inset, 209, 288 - 2 * inset, 191 - inset, 52))
    context.clip(using: .evenOdd)
    context.addPath(rounded(288, 272, 448, 544, 76))
    context.fillPath()
    context.restoreGState()

    let clip = CGMutablePath()
    clip.addPath(rounded(414, 258, 196, 94, 31))
    clip.addEllipse(in: CGRect(x: 455, y: 204, width: 114, height: 114))
    context.saveGState()
    if size > 16 {
        let hole: CGFloat = small ? 52 : 42
        context.addRect(CGRect(x: 0, y: 0, width: 1024, height: 1024))
        context.addEllipse(in: CGRect(x: 512 - hole / 2, y: 259 - hole / 2, width: hole, height: hole))
        context.clip(using: .evenOdd)
    }
    context.addPath(clip)
    context.fillPath()
    context.restoreGState()
}

for size in [16, 32, 64, 128, 256, 512, 1024] {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(context, size: size)
    let bitmap = NSBitmapImageRep(cgImage: context.makeImage()!)
    let png = bitmap.representation(using: .png, properties: [:])!
    try png.write(to: destination.appendingPathComponent("icon-\(size).png"))
}
