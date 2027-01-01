#if DEBUG
import AppKit
import XCTest
import StreamProtocol
@testable import MacViewerKit
@testable import SillViewer

final class NativePointerTests: XCTestCase {
    func testAuxiliaryButtonsAreNegotiatedAndKeepTheirNumbers() {
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        XCTAssertTrue(ViewerSession.supportsInput(.pointer(.leftDown, x: 0, y: 0), list: list))
        XCTAssertNil(AuxiliaryMouseButton(rawValue: 1))
        XCTAssertNil(AuxiliaryMouseButton(rawValue: 5))
        XCTAssertEqual(AuxiliaryMouseButton(rawValue: 2), .middle)
        for button in AuxiliaryMouseButton.allCases {
            XCTAssertTrue(button.down.isPress)
            XCTAssertFalse(button.up.isPress)
            for action in [button.down, button.up] {
                XCTAssertEqual(action.auxiliary, button)
                let event = InputEvent.pointer(action, x: 0.25, y: 0.5)
                list.macAuxiliaryMouse = nil
                XCTAssertFalse(ViewerSession.supportsInput(event, list: list))
                list.macAuxiliaryMouse = true
                XCTAssertTrue(ViewerSession.supportsInput(event, list: list))
                XCTAssertEqual(Wire.decode(InputEvent.self, from: Wire.encode(event)), event)
            }
        }
    }

    func testMagnificationUsesSignedDeltasAndKeepsItsAnchor() {
        var pinch = NativePinch(.magnify)
        let p = CGPoint(x: 0.25, y: 0.75)
        let began = InputEvent.magnify(.began, x: p.x, y: p.y, amount: 0)
        let end = InputEvent.magnify(.ended, x: p.x, y: p.y, amount: 0)
        XCTAssertEqual(pinch.take(.began, at: p, delta: 0), [began])
        XCTAssertEqual(pinch.take(.changed, at: .zero, delta: 0.1),
                       [.magnify(.changed, x: p.x, y: p.y, amount: 0.1)])
        XCTAssertEqual(pinch.take(.changed, at: nil, delta: -0.2),
                       [.magnify(.changed, x: p.x, y: p.y, amount: -0.2)])
        XCTAssertEqual(pinch.take(.cancelled, at: nil, delta: 1), [end])
        XCTAssertNil(pinch.finish())
        XCTAssertTrue(pinch.take(.changed, at: p, delta: 0.1).isEmpty)
        XCTAssertTrue(pinch.take(.began, at: nil, delta: 0.1).isEmpty)
        var list = WindowList(macName: "Fixture", windows: [], active: .desktop)
        XCTAssertFalse(ViewerSession.supportsInput(began, list: list))
        list.pinch = Pinch.generation
        XCTAssertTrue(ViewerSession.supportsInput(began, list: list))
    }
}
#endif
