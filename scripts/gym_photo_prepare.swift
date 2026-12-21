// Re-makes one photo as an upright sRGB JPEG of at most 2000 pixels on its long side, for
// scripts/gym_photo_lib.py, which runs it on a file it cannot make clean by cutting alone: one
// that is not a JPEG (a PNG, an iPhone HEIC), has too many pixels or bytes, is turned by its
// orientation tag, or carries a colour profile the photo rules do not know.
//
// Usage:  /usr/bin/swift scripts/gym_photo_prepare.swift INPUT OUTPUT [QUALITY]
//
// QUALITY is the JPEG quality from 0.1 to 1.0 (0.85 when left out). On a failure it prints one
// line to stderr, writes no file and exits with a status other than 0.
//
// What it does, in order:
//   1. Decodes the FULL image. A camera file often holds a small preview next to the picture;
//      `kCGImageSourceCreateThumbnailFromImageAlways` makes ImageIO ignore it and scale the
//      real picture down, so the result is never a blown-up preview.
//   2. Turns it upright (`kCGImageSourceCreateThumbnailWithTransform`), so the pixels need no
//      orientation tag afterwards. A picture smaller than 2000 pixels keeps its size.
//   3. Draws it into an sRGB bitmap, on white (a see-through PNG gets a white ground, not black).
//   4. Writes that bitmap as a JPEG and passes no properties: nothing of the original's place,
//      date or camera data is carried over. ImageIO still adds a few small segments of its own;
//      gym_photo_lib.py cuts those and then checks the file.
import CoreGraphics
import Foundation
import ImageIO

// The longest side of a prepared photo, in pixels. `MAX_SIDE` in gym_photo_lib.py is the same
// number, and that file's check refuses a larger picture whatever this helper wrote.
let maxSide = 2000
let defaultQuality = 0.85

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data(("gym_photo_prepare: " + message + "\n").utf8))
    exit(1)
}

let arguments = CommandLine.arguments
guard arguments.count == 3 || arguments.count == 4 else {
    fail("usage: gym_photo_prepare.swift INPUT OUTPUT [QUALITY]")
}
let inputURL = URL(fileURLWithPath: arguments[1])
let outputURL = URL(fileURLWithPath: arguments[2])
var quality = defaultQuality
if arguments.count == 4 {
    guard let given = Double(arguments[3]), given >= 0.1, given <= 1.0 else {
        fail("the quality must be a number from 0.1 to 1.0")
    }
    quality = given
}

guard let source = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
      CGImageSourceGetCount(source) > 0 else {
    fail("cannot read the input as an image")
}
guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
      let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
      pixelWidth > 0, pixelHeight > 0 else {
    fail("cannot read the picture's width and height")
}

// Never larger than the picture itself, so a small picture is not scaled up.
let longSide = min(max(pixelWidth, pixelHeight), maxSide)
let thumbnailOptions: [CFString: Any] = [
    kCGImageSourceCreateThumbnailFromImageAlways: true,
    kCGImageSourceCreateThumbnailWithTransform: true,
    kCGImageSourceThumbnailMaxPixelSize: longSide,
]
guard let upright = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary)
else {
    fail("cannot decode the picture")
}
guard max(upright.width, upright.height) <= maxSide else {
    fail("the decoded picture is larger than \(maxSide) pixels")
}

guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(data: nil, width: upright.width, height: upright.height,
                              bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
    fail("cannot make the sRGB bitmap")
}
let whole = CGRect(x: 0, y: 0, width: upright.width, height: upright.height)
context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
context.fill(whole)
context.interpolationQuality = .high
context.draw(upright, in: whole)
guard let flattened = context.makeImage() else {
    fail("cannot read the sRGB bitmap back")
}

guard let destination = CGImageDestinationCreateWithURL(
    outputURL as CFURL, "public.jpeg" as CFString, 1, nil) else {
    fail("cannot open the output file")
}
// Only the quality: no Exif, GPS or TIFF dictionary is handed over.
let writeOptions: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
CGImageDestinationAddImage(destination, flattened, writeOptions as CFDictionary)
guard CGImageDestinationFinalize(destination) else {
    try? FileManager.default.removeItem(at: outputURL)
    fail("cannot write the JPEG")
}
