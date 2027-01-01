import AppKit
import StreamProtocol

/// AppKit keeps the root menus. A submenu is fetched afresh each time it opens.
/// Tokens identify the open menu and versions identify the remote app.
@MainActor
final class StudioMenus: NSObject, NSMenuDelegate {
    weak var bar: NSMenu?
    var action: ((FetchMenu, Bool) -> Void)?
    private var roots = [NSMenuItem]()
    private var version: Int?
    private var next = -1
    private weak var waiting: NSMenu?
    private final class Branch: NSMenu {
        var request: FetchMenu?
    }
    func clear() {
        for item in roots where item.menu === bar { bar?.removeItem(item) }
        roots.removeAll()
        version = nil
        waiting = nil
    }
    func update(_ menu: MacMenu) {
        if let list = menu.menus, let version = menu.version, menu.stale != true {
            clear()
            self.version = version
            for entry in list.prefix(24) {
                guard let item = make(entry, root: true) else { continue }
                roots.append(item)
                bar?.insertItem(item, at: min(roots.count, bar?.items.count ?? 0))
            }
            return
        }
        guard menu.answering == next, let target = waiting else { return }
        waiting = nil
        target.removeAllItems()
        guard menu.version == version, menu.stale != true, let entries = menu.items else {
            target.addItem(withTitle: "메뉴가 변경되었습니다", action: nil, keyEquivalent: "").isEnabled = false
            return
        }
        for entry in entries.prefix(500) {
            if entry.separator == true { target.addItem(.separator()) }
            else if let item = make(entry, root: false) { target.addItem(item) }
        }
    }
    private func make(_ entry: MacMenuItem, root: Bool) -> NSMenuItem? {
        guard let title = entry.title, !title.isEmpty, let id = entry.id, let version else { return nil }
        let request = FetchMenu(version: version, id: id, title: title)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = entry.enabled != false
        item.state = (entry.mark ?? "").isEmpty ? .off : .on
        if root || entry.submenu == true {
            let child = Branch(title: title)
            child.autoenablesItems = false
            child.delegate = self
            child.request = request
            item.submenu = child
        } else {
            item.representedObject = request
            item.target = self
            item.action = #selector(press(_:))
        }
        return item
    }
    func menuWillOpen(_ menu: NSMenu) {
        guard var request = (menu as? Branch)?.request, request.version == version else { return }
        waiting = menu
        next -= 1
        request.token = next
        menu.removeAllItems()
        menu.addItem(withTitle: "불러오는 중…", action: nil, keyEquivalent: "").isEnabled = false
        action?(request, false)
    }
    @objc private func press(_ sender: NSMenuItem) {
        guard var request = sender.representedObject as? FetchMenu, request.version == version else { return }
        next -= 1
        request.token = next
        action?(request, true)
    }
}
