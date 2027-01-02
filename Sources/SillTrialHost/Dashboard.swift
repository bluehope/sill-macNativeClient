import AppKit
import SwiftUI

@MainActor struct Dashboard: View {
    @ObservedObject var model: StudioModel
    @State private var copied = false
    private var info: Snapshot { model.state }
    private var accent: Color { info.needsInputPermission ? .orange : info.ready ? (info.online > 0 ? .green : .teal) : .secondary }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "macstudio.fill").font(.title2)
                    .foregroundStyle(.white).frame(width: 38, height: 38)
                    .background(LinearGradient(colors: [.indigo, .purple], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 3) {
                    Text(Trial.name).font(.headline)
                    HStack(spacing: 5) {
                        Circle().fill(accent).frame(width: 7, height: 7)
                        Text(info.statusLine).font(.callout).lineLimit(2)
                    }
                }
                Spacer()
                if model.busy || model.stopping {
                    ProgressView().controlSize(.small)
                } else if model.running {
                    Button("Host 중지") { model.ask(.stop) }
                } else {
                    Button(model.conflict ? "다시 시작" : "Host 시작") { model.start() }
                        .buttonStyle(.borderedProminent).tint(.indigo)
                }
            }
            if let decision = model.confirmation {
                VStack(alignment: .leading, spacing: 9) {
                    Text(decision.message).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("취소") { model.confirmation = nil }.keyboardShortcut(.cancelAction)
                        Button(decision.label, role: .destructive) { model.perform(decision) }
                    }
                }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            }
            if model.conflict {
                Label("다른 Host가 \(String(Trial.port))번 포트를 사용 중입니다.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("기존 연결은 그대로 유지됩니다. 그 Host를 종료한 뒤 여기에서 다시 시작하세요.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            } else if info.ready {
                if model.confirmation == nil { connection }
                devices
            } else if !model.running && !model.busy {
                Text("Host를 시작하면 MacBook에서 \(Trial.macName)를 선택할 수 있습니다.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if !info.warning.isEmpty { Text(info.warning).foregroundStyle(.orange).font(.callout) }
            Spacer(minLength: 0)
            if model.running && !model.stopping && model.confirmation == nil {
                VStack(alignment: .leading, spacing: 7) {
                    permission("화면 기록", info.screen, .screen, "ScreenCapture")
                    permission(info.input && !info.canPost ? "원격 입력" : "손쉬운 사용",
                               info.input && info.canPost, .accessibility, "Accessibility")
                    permission("클립보드 보내기", info.clipboard, .clipboard, "Pasteboard")
                    if info.needsInputPermission {
                        Text(info.canPost
                             ? "창 제어를 위해 손쉬운 사용에서 \(Trial.name)를 켜세요."
                             : "클릭과 키 입력을 쓰려면 Studio의 손쉬운 사용에서 \(Trial.name)를 켜세요. 연결은 유지해도 됩니다.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    } else if !info.screen {
                        Text("Studio에서 화면 기록을 허용하세요.").font(.caption)
                    } else if !info.clipboard {
                        Text("여기서 복사한 내용을 MacBook에서 쓰려면 ‘다른 앱에서 붙여넣기’에서 \(Trial.name)를 허용하세요.")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Divider()
            HStack {
                Text(Trial.macName).foregroundStyle(.secondary).font(.caption)
                Spacer()
                Button("앱 종료") { model.ask(.quit) }.buttonStyle(.link).disabled(model.stopping)
            }
        }
        .padding(18).frame(width: 364, height: 580, alignment: .topLeading)
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(info.address.isEmpty ? Trial.macName : "\(info.address):\(String(Trial.port))")
                    .font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Spacer()
                if !info.address.isEmpty {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString("\(info.address):\(Trial.port)", forType: .string)
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now()+1.5) { copied = false }
                    } label: { Image(systemName: copied ? "checkmark" : "doc.on.doc") }
                    .help("포트를 포함한 주소 복사").buttonStyle(.plain).accessibilityLabel("호스트 주소 복사")
                }
            }
            Divider()
            if !info.pin.isEmpty && Date() < info.deadline {
                HStack {
                    Text("페어링 코드").font(.callout)
                    Text(info.deadline, style: .timer).monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button("취소") { model.send(.cancel) }.buttonStyle(.link)
                }
                Text(info.pin).font(.system(size: 25, weight: .semibold, design: .monospaced))
                    .minimumScaleFactor(0.7).lineLimit(1).frame(maxWidth: .infinity)
            } else {
                Button { model.send(.pair) } label: {
                    Label("페어링 코드 보기", systemImage: "number.square").frame(maxWidth: .infinity)
                }.controlSize(.large)
            }
        }.padding(12).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
    private var devices: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("연결 기기  \(info.online)").font(.headline)
                Spacer()
                Text(info.picture).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            if info.peers.isEmpty {
                Text("MacBook의 Viewer에 페어링 코드를 입력하세요.").foregroundStyle(.secondary).font(.callout)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(info.peers) { peer in
                            HStack(spacing: 9) {
                                Image(systemName: "laptopcomputer").foregroundStyle(peer.online ? Color.green : .secondary)
                                VStack(alignment: .leading) {
                                    Text(verbatim: peer.name).lineLimit(1)
                                    Text(peer.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if peer.removable && model.confirmation == nil {
                                    Button("해제") { model.ask(.forget(peer)) }.controlSize(.small)
                                }
                            }
                        }
                    }
                }.frame(maxHeight: 98)
            }
        }
    }
    private func permission(_ name: String, _ granted: Bool, _ action: Action, _ pane: String) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? Color.green : Color.orange)
            Text(name).font(.callout)
            Spacer()
            if granted { Text("허용됨").font(.caption).foregroundStyle(.secondary) }
            else {
                Button("권한 요청") { model.send(action) }.controlSize(.small)
                Button("설정 열기") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
                        NSWorkspace.shared.open(url)
                    }
                }.controlSize(.small)
            }
        }
    }
}
