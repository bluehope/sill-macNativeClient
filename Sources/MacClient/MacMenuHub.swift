/// StreamClient says here that the other Mac's top level changed, and the menu bar (MainMenu) rebuilds from it.
final class MacMenuHub {
    static let shared = MacMenuHub()
    var onChange: ((StreamClient) -> Void)?
    func menusChanged(_ client: StreamClient) {
        onChange?(client)
        #if DEBUG
        MacMenus.testIfAsked(client)   // -SillMenuTest 1|press
        #endif
    }
}
