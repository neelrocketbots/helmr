#!/usr/bin/env swift
// Turns the README screenshots into the website's WebP files.
//
//   swift Scripts/site-screenshots.swift .github/images site/images
//
// The README shots (ScreenshotTests.swift) sit on a 16 pt margin of window background. The site
// shows the cards floating on the page, so for each card shot this finds the card's outline,
// crops to one pixel outside it and makes everything outside a rounded rectangle transparent.
// The settings shot is a whole window and is kept as it is. Every result goes through
// `cwebp -exact -alpha_q 100`, so the transparent corners survive. Needs cwebp (brew install webp).
import AppKit

let cardShots = ["panel", "runner-running", "runner-needs-you", "runner-isolated", "setup-runner-type", "setup-engine", "setup-done"]
let windowShots = ["settings"]
let cornerRadius = 22.0  // 2x pixels: the card's 10 pt radius plus the pixel kept around its outline

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 3 else { fail("usage: site-screenshots.swift <readme-images-dir> <site-images-dir>") }
let source = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let target = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)

func load(_ url: URL) -> CGImage {
    guard let data = try? Data(contentsOf: url), let rep = NSBitmapImageRep(data: data), let image = rep.cgImage
    else { fail("cannot read \(url.path)") }
    return image
}

func context(_ width: Int, _ height: Int) -> CGContext {
    CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// Pixels of an image as RGBA bytes, top row first.
func pixels(_ image: CGImage) -> (bytes: [UInt8], stride: Int) {
    let ctx = context(image.width, image.height)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let stride = ctx.bytesPerRow
    return (Array(UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: stride * image.height)), stride)
}

/// The card's outer edges: along the middle column and row, the first and last pixels that
/// differ from the margin colour, which is read 16 px in from the left and the top.
func cardBounds(_ image: CGImage) -> CGRect {
    let (p, stride) = pixels(image)
    func pixel(_ x: Int, _ y: Int) -> [Int] { (0..<4).map { Int(p[y * stride + x * 4 + $0]) } }
    func differs(_ a: [Int], _ b: [Int]) -> Bool { zip(a, b).contains { abs($0 - $1) > 6 } }
    let midX = image.width / 2, midY = image.height / 2
    let columnRef = pixel(midX, 16), rowRef = pixel(16, midY)
    let ys = (16..<image.height).filter { differs(pixel(midX, $0), columnRef) }
    let xs = (16..<image.width).filter { differs(pixel($0, midY), rowRef) }
    guard let top = ys.first, let bottom = ys.last, let left = xs.first, let right = xs.last
    else { fail("no card found in a \(image.width)x\(image.height) image") }
    return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
}

func crop(_ image: CGImage) -> CGImage {
    let card = cardBounds(image).insetBy(dx: -1, dy: -1)
    let width = Int(card.width), height = Int(card.height)
    let ctx = context(width, height)
    ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
                       cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil))
    ctx.clip()
    // CGContext's origin is bottom left; the card's rectangle is measured from the top.
    ctx.draw(image, in: CGRect(x: -card.minX, y: card.maxY - CGFloat(image.height),
                               width: CGFloat(image.width), height: CGFloat(image.height)))
    return ctx.makeImage()!
}

func encode(_ image: CGImage, to webp: URL) {
    let png = FileManager.default.temporaryDirectory.appendingPathComponent("site-screenshot-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: png) }
    guard let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { fail("cannot make a PNG") }
    try! data.write(to: png)
    let task = Process()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = ["cwebp", "-quiet", "-q", "90", "-exact", "-alpha_q", "100", png.path, "-o", webp.path]
    do { try task.run() } catch { fail("cannot run cwebp: \(error)") }
    task.waitUntilExit()
    if task.terminationStatus != 0 { fail("cwebp failed for \(webp.lastPathComponent)") }
    print("\(webp.lastPathComponent) \(image.width)x\(image.height)")
}

for name in cardShots + windowShots {
    let image = load(source.appendingPathComponent("\(name)-dark.png"))
    encode(cardShots.contains(name) ? crop(image) : image, to: target.appendingPathComponent("\(name)-dark.webp"))
}
