import AppKit
import MacViewerKit
import UniformTypeIdentifiers

@MainActor
final class DiagnosticPanel: NSPanel {
    private let save = NSButton(title: "진단 저장…", target: nil, action: nil)
    private var labels = [NSTextField]()
    private(set) var report: StreamDiagnostics?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 494, height: 398),
                   styleMask: [.titled, .closable], backing: .buffered, defer: false)
        title = "연결 진단"
        isReleasedWhenClosed = false
        let rows = NSStackView()
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 12
        rows.translatesAutoresizingMaskIntoConstraints = false
        contentView!.addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 20),
            rows.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor, constant: -20),
            rows.topAnchor.constraint(equalTo: contentView!.topAnchor, constant: 20)
        ])
        for title in ["요청 / 수신 크기", "요청 / 수신 HEVC", "표시 갱신 최장 간격", "마지막 표시 이후",
                      "영상 제출 최장 간격", "Host 송신 대기", "최근 복구 사유",
                      "QoE 보고", "최근 렌더러 집계", "디코드 / 합성 지연"] {
            let key = NSTextField(labelWithString: title)
            key.textColor = .secondaryLabelColor
            key.widthAnchor.constraint(equalToConstant: 136).isActive = true
            let value = NSTextField(labelWithString: "—")
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            labels.append(value)
            let row = NSStackView(views: [key, value])
            row.alignment = .firstBaseline
            rows.addArrangedSubview(row)
        }
        let note = NSTextField(wrappingLabelWithString:
            "현재 주 스트림 · 표시 간격은 렌더러 통계로 약 100ms마다 추정합니다. 정지 화면도 긴 간격으로 기록됩니다. QoE 보고는 고급 전송 설정에서 별도로 끌 수 있습니다.")
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: 12)
        note.preferredMaxLayoutWidth = 450
        rows.addArrangedSubview(note)
        save.target = self
        save.action = #selector(exportReport)
        rows.addArrangedSubview(save)
        update(nil)
        center()
    }

    func update(_ value: StreamDiagnostics?) {
        report = value
        save.isEnabled = value != nil
        guard let value else {
            labels.forEach { $0.stringValue = "—" }
            labels[0].stringValue = "영상 대기 중"
            return
        }
        for (label, line) in zip(labels, Self.lines(value)) { label.stringValue = line }
    }

    static func lines(_ r: StreamDiagnostics) -> [String] {
        func pixels(_ w: Int?, _ h: Int?) -> String {
            guard let w, let h else { return "—" }
            return "\(w)×\(h)"
        }
        func ms(_ time: Int?) -> String { time.map { "\($0) ms" } ?? "—" }
        let queue: String
        if let bytes = r.pendingBytes, let wait = r.noProgressMS {
            queue = "\(bytes) B · 진행 없음 \(wait) ms"
        } else { queue = r.queueSupported ? "응답 대기 중" : "Host 미지원" }
        let repair: String
        switch r.recovery {
        case .missingProgress: repair = "수신 정체 · 키프레임 요청"
        case .reselect: repair = "수신 정체 · 소스 재선택"
        case .mediaReconnect: repair = "영상 중단 · 재접속"
        case .transportRetry: repair = "연결 중단 · 재접속"
        case .rendererNeedsKey: repair = "렌더러 기준 프레임 필요"
        case .rejectedFrame: repair = "영상 제출 거부"
        case nil: repair = "없음"
        }
        let reports = r.renderer.map { "\($0.messages)회 · \($0.wireBytes) B" } ?? "꺼짐 또는 미지원"
        let latest = r.renderer?.latest.map {
            "\($0.frames)장 · 폐기 \($0.dropped) · 손상 \($0.corrupt) · 평균 \(String(format: "%.2f", $0.delayMS)) ms"
        } ?? "—"
        return [pixels(r.requestedWidth, r.requestedHeight) + "  /  " + pixels(r.width, r.height),
                (r.requestedColor?.label ?? "—") + "  /  " + (r.color?.label ?? "—"),
                ms(r.maxDisplayGapMS), ms(r.sinceDisplayMS), ms(r.maxSubmissionGapMS), queue, repair,
                reports, latest, "미상 · 개별 시각을 제공하지 않음"]
    }

    @objc private func exportReport() {
        guard let report else { return }
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.json]
        picker.nameFieldStringValue = "Sill-Diagnostics.json"
        picker.beginSheetModal(for: self) { [weak self] result in
            guard let self, self.report != nil, result == .OK, let url = picker.url else { return }
            do { try report.encoded().write(to: url, options: .atomic) }
            catch { NSAlert(error: error).beginSheetModal(for: self) }
        }
    }
}
