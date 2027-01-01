import XCTest
import CryptoKit
import StreamProtocol
@testable import MacViewerKit

final class NativeParityTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var wire = [(StreamMessageKind, Data)]()
    private lazy var files = NativeFiles(emit: { [weak self] in self?.wire.append(($0, $1)) }, feedback: { _ in })
    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    override func tearDownWithError() throws {
        files.reset()
        try FileManager.default.removeItem(at: folder)
    }
    private func readControl() throws -> FileTransfer {
        let item = try XCTUnwrap(wire.first)
        wire.removeFirst()
        XCTAssertEqual(item.0, .fileTransfer)
        return try XCTUnwrap(FileTransfer.parse(item.1))
    }
    func testBoundedSend() throws {
        let data = Data(repeating: 24, count: 1_000_013)
        let url = folder.appendingPathComponent("자료.txt")
        try data.write(to: url)
        files.offer([url], at: nil)
        let request = try readControl()
        let transfer = try XCTUnwrap(request.transfer)
        let file = try XCTUnwrap(request.files?.first)
        XCTAssertTrue(wire.isEmpty)
        files.handle(.accepted(transfer: transfer))
        var result = Data()
        XCTAssertLessThan(wire.reduce(0) { $0 + $1.1.count }, data.count)
        while wire.first?.0 == .fileChunk {
            let part = try XCTUnwrap(FileChunk.unpack(wire.removeFirst().1))
            XCTAssertEqual(part.offset, UInt64(result.count))
            XCTAssertEqual(part.id, file.id)
            result.append(part.bytes)
            files.handle(.ack(transfer: transfer, file: file.id, offset: UInt64(result.count)))
        }
        XCTAssertEqual(result, data)
        XCTAssertEqual(try readControl().sha256, Base64URL.encode(Data(SHA256.hash(data: data))))
        files.handle(.done(transfer: transfer, kept: [file.name], place: "Studio"))
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        files.offer([link], at: nil)
        XCTAssertTrue(wire.isEmpty)
    }
    func testPickAndCleanup() throws {
        let url = folder.appendingPathComponent("원본.txt")
        let original = Data([1])
        try original.write(to: url)
        let data = Data([2, 3, 4])
        let item = FileTransfer.File(id: 17, name: url.lastPathComponent, size: 3)
        files.handle(.offer(transfer: 1, files: [item], asked: true))
        XCTAssertEqual(try readControl().knownReason, .declined)
        for mode in ["interrupt", "damaged", "ok"] {
            files.request(into: folder)
            let id = try XCTUnwrap(readControl().transfer)
            files.handle(.offer(transfer: id, files: [item], asked: true))
            XCTAssertEqual(try readControl(), .accepted(transfer: id))
            files.chunk(FileChunk.pack(id: 17, name: "", total: 3, offset: 0, bytes: data))
            if mode == "interrupt" { files.reset() }
            else {
                let hash = SHA256.hash(data: mode == "ok" ? data : original)
                files.handle(.end(transfer: id, file: 17, sha256: Base64URL.encode(Data(hash))))
            }
            wire.removeAll()
            XCTAssertEqual(try Data(contentsOf: url), original)
            let saved = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent != url.lastPathComponent }
            XCTAssertEqual(saved.count, mode == "ok" ? 1 : 0)
            if mode == "ok" { XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved.first)), data) }
        }
    }
}

extension NativeParityTests {
    func testDragControlIsBoundToSourceAndTransfer() throws {
        let start = MacDrag("begin", id: 17, source: .desktop, point: CGPoint(x: 0.1, y: 0.5))
        XCTAssertTrue(start.isPosition)
        for op in ["move","end","cancel"] {
            XCTAssertTrue(MacDrag(op,id:17,source:.desktop).follows(start))
            XCTAssertFalse(MacDrag(op,id:17,source:.window(77)).follows(start))
            XCTAssertFalse(MacDrag(op,id:18,source:.desktop).follows(start))
        }
        XCTAssertFalse(start.follows(start))
        XCTAssertFalse(MacDrag("move",id:17,source:.desktop,point:CGPoint(x:2,y:0)).follows(start))
        XCTAssertFalse(MacDrag("fetch",id:17,source:.desktop,request:1).follows(start))
        let url=folder.appendingPathComponent("copied.txt")
        try Data([5,6]).write(to:url)
        files.offer([url],at:nil,drag:start)
        XCTAssertEqual(wire.first?.0,.macFileDrag)
        let token = try XCTUnwrap(Wire.decode(MacDrag.self,from:wire.removeFirst().1))
        let ask = try readControl()
        XCTAssertEqual(ask.transfer,token.id)
        XCTAssertEqual(ask.files?.first?.name,"copied.txt")
        XCTAssertTrue(wire.isEmpty)
        files.handle(.cancel(transfer:17,reason:.declined))
        XCTAssertEqual(try Data(contentsOf:url),Data([5,6]))
    }

    func testFinderPromiseCompletesOnceAndNeverReplacesData() throws {
        let event = MacDrag("offer",id:73,source:.desktop,name:"book.txt")
        let url=folder.appendingPathComponent("book 2.txt")
        let original=Data([3,5,7])
        var results=[Bool]()
        func start() throws -> UInt32 {
            files.fetch(event,to:url){ results.append($0 == nil) }
            XCTAssertEqual(wire.first?.0,.macFileDrag)
            let request = try XCTUnwrap(Wire.decode(MacDrag.self,from:wire.removeFirst().1))
            XCTAssertEqual(request.id,event.id)
            XCTAssertEqual(request.operation,"fetch")
            return try XCTUnwrap(request.request)
        }
        let interrupted = try start()
        files.reset()
        files.handle(.offer(transfer:interrupted,files:[.init(id:9,name:"book.txt",size:3)],asked:true))
        XCTAssertEqual(try readControl().knownReason,.declined)
        XCTAssertEqual(results,[false])
        let mismatch = try start()
        files.handle(.offer(transfer:mismatch,files:[.init(id:9,name:"other.txt",size:3)],asked:true))
        XCTAssertEqual(try readControl().knownReason,.damaged)
        XCTAssertEqual(results,[false,false])
        let good = try start()
        files.handle(.offer(transfer:good,files:[.init(id:9,name:"book.txt",size:3)],asked:true))
        XCTAssertEqual(try readControl(),.accepted(transfer:good))
        files.chunk(FileChunk.pack(id:9,name:"",total:3,offset:0,bytes:original))
        files.handle(.end(transfer:good,file:9,sha256:Base64URL.encode(Data(SHA256.hash(data:original)))))
        files.reset()
        XCTAssertEqual(results,[false,false,true])
        files.fetch(event,to:url){ results.append($0 == nil) }
        XCTAssertEqual(results,[false,false,true,false])
        XCTAssertEqual(try Data(contentsOf:url),original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath:folder.path),["book 2.txt"])
    }
}
