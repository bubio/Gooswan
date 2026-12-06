// Center the icon in a transparent 1024px canvas at the macOS template scale (824/1024).
import AppKit

if CommandLine.arguments.count < 3 || CommandLine.arguments.count > 4 {
    fputs("Usage: pad_icon.swift input.png output.png [body-px]\n", stderr)
    exit(2)
}
let canvas = 1024
let body = CommandLine.arguments.count == 4 ? Int(CommandLine.arguments[3]) ?? 824 : 824
guard let source = NSBitmapImageRep(data: try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))),
      let image = source.cgImage,
      let context = CGContext(data: nil, width: canvas, height: canvas, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fputs("Could not read input\n", stderr)
    exit(1)
}
context.interpolationQuality = .high
let inset = (canvas - body) / 2
context.draw(image, in: CGRect(x: inset, y: inset, width: body, height: body))
guard let output = context.makeImage(),
      let data = NSBitmapImageRep(cgImage: output).representation(using: .png, properties: [:]) else {
    fputs("Could not encode PNG\n", stderr)
    exit(1)
}
try data.write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
