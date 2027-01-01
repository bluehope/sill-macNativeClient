import Foundation

func image(_ pixel: (Int, Int) -> UInt8) -> [UInt8] {
    var output = [UInt8]()
    for y in 0..<11 {
        for x in 0..<13 {
            let v = pixel(x, y)
            output += [v, v, v, 255]
        }
    }
    return output
}

func compare(_ a: [UInt8], _ b: [UInt8]) throws -> Score {
    try score(a, b, width: 13, height: 11)
}

let dark = image { _, _ in 0 }
let light = image { _, _ in 255 }
let inverse = try compare(dark, light)
precondition(inverse.luma_mae == 255 && inverse.rgb_mae == 255 && inverse.psnr_db == 0)
precondition(abs(inverse.block_ssim - 1.0/10001.0) < 1e-10)
precondition(inverse.edge_error_pct == nil && inverse.alignment == "ambiguous")
func mark(_ x: Int, _ y: Int) -> UInt8 { (x == 5 && y == 4) ? 200 : 0 }
let ref = image(mark)
let exact = try compare(ref, image(mark))
precondition(exact.exact_luma && exact.psnr_db == nil && exact.block_ssim == 1)
precondition(exact.alignment == "center" && exact.edge_error_pct == 0)
let half = try compare(ref, image { mark($0, $1)/2 })
precondition(half.edge_error_pct == 50 && half.block_ssim < 1 && half.alignment == "center")
precondition(abs(half.psnr_db! - 10 * log10(255.0 * 255 * 99 / 10000)) < 1e-10)
let moved = try compare(ref, image { mark($0 - 1, $1) })
precondition(moved.alignment == "shifted")
var red = dark
red[(4*13 + 4)*4 + 2] = 128
let colour = try compare(dark, red)
precondition(colour.luma_mae == 27.0/99 && colour.rgb_mae == 128.0/297)
do {
    _ = try compare(ref, [])
    fatalError("accepted a truncated crop")
} catch Failure.invalidDimensions {}
print("picture-quality: constant, contrast, channel, registration and size checks passed")
