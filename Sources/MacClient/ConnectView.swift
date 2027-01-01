import SwiftUI
import StreamProtocol

/// The window before a session: the Macs the network lists and the paired ones away from home, the status line, and
/// pairing (a Mac's code at home, or Add a Mac with an address and a code, or a pasted sill://pair link).
struct ConnectView: View {
    @ObservedObject var client: StreamClient
    @State private var adding = false
    @State private var address = ""
    @State private var code = ""
    @State private var homeCode = ""
    @State private var link = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title2.weight(.semibold))
            Text(client.status).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            pairingLine

            if let pending = client.pendingLink {
                linkConfirmation(pending)
            } else if let ask = client.homeAsk {
                homeCard(ask)
            } else if adding {
                addCard
            } else {
                rows
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: 560, alignment: .topLeading)
        .frame(minWidth: 420, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
    }

    private var title: String {
        if client.pendingLink != nil || adding { return "Add a Mac" }
        if let ask = client.homeAsk { return "Pair with \(ask.name)" }
        return "Connect to a Mac"
    }

    @ViewBuilder private var pairingLine: some View {
        switch client.pairing {
        case .idle: EmptyView()
        case .working(let text): Label(text, systemImage: "hourglass").foregroundStyle(.secondary)
        case .paired(let name): Label("Paired with \(name).", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .failed(let problem): Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var rows: some View {
        List {
            ForEach(client.macs) { mac in
                Button { client.connect(to: mac) } label: {
                    HStack {
                        Image(systemName: "desktopcomputer").frame(width: 24)
                        Text(mac.name)
                        Spacer()
                        if let word = mac.word { Text(word).foregroundStyle(.secondary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 4)
                .accessibilityLabel([mac.name, mac.word].compactMap { $0 }.joined(separator: ", "))
                .contextMenu { menu(for: mac) }
            }
        }
        .listStyle(.inset)
        .frame(minHeight: 120, maxHeight: 360)
        Button("Add a Mac…") {
            client.pairing = .idle
            adding = true
        }
        if client.macs.isEmpty {
            Text("The other Mac has to be on the same network as this one. Away from home, add it once with a code from that Mac.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func menu(for mac: FoundMac) -> some View {
        if let id = mac.macID { Button("Forget \(mac.name)", role: .destructive) { client.forget(id) } }
    }

    /// A Mac here that asks for its code first.
    private func homeCard(_ ask: HomeAsk) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On \(ask.name), choose Pair a Device in Sill’s menu, then enter the 12-digit code it shows.").fixedSize(horizontal: false, vertical: true)
            TextField("Code", text: $homeCode)
                .textFieldStyle(.roundedBorder)
                .font(.system(.title3, design: .monospaced))
                .onSubmit { client.pairHome(code: homeCode) }
            HStack {
                Button("Cancel") { client.homeAsk = nil; homeCode = "" }
                Spacer()
                Button("Pair") { client.pairHome(code: homeCode) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(homeCode.filter(\.isNumber).count < 12)
            }
        }
        .onDisappear { homeCode = "" }
    }

    /// Add a Mac: the address the other Mac's pairing window gives and its code, or the whole link
    /// (copied from that window, or opened from Messages).
    private var addCard: some View {
        Form {
            Section("With the address and code") {
                TextField("Address", text: $address, prompt: Text("name.tailnet.ts.net or 100.101.102.103"))
                TextField("Code", text: $code, prompt: Text("12 digits"))
                    .font(.system(.body, design: .monospaced))
                Button("Pair") { client.pairTyped(code: code, address: address) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(address.isEmpty || code.filter(\.isNumber).count < 12)
            }
            Section("Or with a pairing link") {
                TextField("Link", text: $link, prompt: Text("sill://pair?…"))
                HStack {
                    Button("Paste") { link = NSPasteboard.general.string(forType: .string) ?? link }
                    Button("Pair with Link") { pairLink() }.disabled(link.isEmpty)
                }
            }
            HStack {
                Spacer()
                Button("Done") {
                    if case .working = client.pairing { client.cancelPairing() }
                    client.pairing = .idle
                    adding = false
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: client.connected) { _, connected in if connected { adding = false } }
    }

    private func pairLink() {
        switch PairLink.parse(link.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .success(let parsed): client.pair(parsed)
        case .failure: client.pairing = .failed("That is not a Sill pairing link.")
        }
    }

    private func linkConfirmation(_ pending: PairLink) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Pair this Mac with \(pending.name)?")
            HStack {
                Button("Cancel") { client.pendingLink = nil }
                Spacer()
                Button("Pair") { client.pair(pending) }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
