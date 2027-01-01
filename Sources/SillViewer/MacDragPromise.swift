import AppKit
import UniformTypeIdentifiers
import MacViewerKit
import StreamProtocol

/// Finder chooses the destination. The Host sees only the one-use ID.
final class MacDragPromise: NSObject, NSFilePromiseProviderDelegate, NSDraggingSource {
    private let name: String
    private let offer: MacDrag
    private weak var session: ViewerSession?
    init(_ offer: MacDrag, _ name: String, _ session: ViewerSession) {
        self.offer = offer
        self.name = name
        self.session = session
    }
    @MainActor func begin(_ view: NSView, event: NSEvent) {
        let type = UTType(filenameExtension:(name as NSString).pathExtension) ?? .data
        let provider = NSFilePromiseProvider(fileType:type.identifier,delegate:self)
        provider.userInfo = self
        let item = NSDraggingItem(pasteboardWriter:provider)
        let pt = view.convert(event.locationInWindow,from:nil)
        item.setDraggingFrame(NSRect(origin:pt,size:CGSize(width:32,height:32)),contents:NSWorkspace.shared.icon(for:type))
        view.beginDraggingSession(with:[item],event:event,source:self)
    }
    func draggingSession(_ session:NSDraggingSession, sourceOperationMaskFor context:NSDraggingContext) -> NSDragOperation { .copy }
    func operationQueue(for filePromiseProvider:NSFilePromiseProvider) -> OperationQueue { .main }
    func filePromiseProvider(_ provider:NSFilePromiseProvider, fileNameForType type:String) -> String { name }
    func filePromiseProvider(_ provider:NSFilePromiseProvider, writePromiseTo url:URL, completionHandler done:@escaping (Error?) -> Void) {
        guard let session, url.isFileURL else { return done(CocoaError(.userCancelled)) }
        session.fetchDrag(offer, to:url, done:done)
    }
}
