import Foundation

do {
    let args = CommandLine.arguments
    guard args.count == 5, let width = Int(args[1]), let height = Int(args[2]) else { throw Failure.usage }
    let urls = args[3...4].map { URL(fileURLWithPath: $0) }
    let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
    let ids = try urls.map { try $0.resolvingSymlinksInPath().resourceValues(forKeys: keys).fileResourceIdentifier }
    guard let first = ids[0], let second = ids[1], !first.isEqual(second) else { throw Failure.sameFile }
    let inputs = try urls.map { [UInt8](try Data(contentsOf: $0)) }
    let result = try score(inputs[0], inputs[1], width: width, height: height)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    print(String(decoding: try encoder.encode(result), as: UTF8.self))
} catch {
    FileHandle.standardError.write(Data("picture-quality: \(error)\nUsage: picture-quality WIDTH HEIGHT reference.bgra decoded.bgra\n".utf8))
    exit(2)
}
