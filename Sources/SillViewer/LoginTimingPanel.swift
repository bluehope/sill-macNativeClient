import AppKit
import MacViewerKit
import UniformTypeIdentifiers

/// Manual observations are click offsets from the user's start button. Never
/// infer field focus, typed characters, or authentication from a frame change.
@MainActor
final class LoginTimingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    private(set) var phase = LoginObserver.Phase.waiting
    private(set) var report = LoginTiming()
    private var started: Double?
    private var generation = 0
    private let status = NSTextField(labelWithString: "")
    private let begin = NSButton(title: "관찰 시작", target: nil, action: nil)
    private let save = NSButton(title: "결과 저장…", target: nil, action: nil)
    private var automatic = [NSTextField]()
    private var buttons = [NSButton]()
    private var offsets = [NSTextField]()
    private static let stages: [(String, WritableKeyPath<LoginTiming, Int?>)] = [
        ("화면 보임", \.screenVisibleMS), ("입력란 보임", \.fieldVisibleMS),
        ("포커스 보임", \.focusVisibleMS), ("첫 반응 보임", \.firstResponseMS)
    ]

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 354, height: 382),
                   styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "로그인 반응 측정"
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = true
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 18),
            stack.topAnchor.constraint(equalTo: contentView!.topAnchor, constant: 16)
        ])
        status.font = .boldSystemFont(ofSize: 13)
        stack.addArrangedSubview(status)
        func line(_ left: NSView) -> NSTextField {
            left.widthAnchor.constraint(equalToConstant: 201).isActive = true
            let stamp = NSTextField(labelWithString: "—")
            stamp.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            let row = NSStackView(views: [left, stamp])
            row.alignment = .centerY
            stack.addArrangedSubview(row)
            return stamp
        }
        for name in ["잠금 통지 → 첫 기준 프레임 제출", "해제 통지 → 첫 기준 프레임 제출"] {
            automatic.append(line(NSTextField(labelWithString: name)))
        }
        let note = NSTextField(wrappingLabelWithString:
            "잠금 중 관찰을 시작하고, 확인한 단계만 누르세요. 아래 값은 시작부터 클릭까지의 시간입니다. 키나 화면은 기록하지 않습니다.")
        note.preferredMaxLayoutWidth = 314
        note.widthAnchor.constraint(equalToConstant: 314).isActive = true
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        stack.addArrangedSubview(note)
        begin.target = self
        begin.action = #selector(start)
        stack.addArrangedSubview(begin)
        for (i, stage) in Self.stages.enumerated() {
            let button = NSButton(title: stage.0, target: self, action: #selector(mark(_:)))
            button.tag = i
            buttons.append(button)
            offsets.append(line(button))
        }
        save.target = self
        save.action = #selector(export)
        stack.addArrangedSubview(save)
        refresh()
        if let area = NSScreen.main?.visibleFrame {
            setFrameTopLeftPoint(NSPoint(x: area.maxX - frame.width - 20, y: area.maxY - 24))
        }
    }

    func reset() {
        generation += 1
        phase = .waiting
        started = nil
        report = LoginTiming()
        refresh()
    }

    func update(_ next: LoginObserver.Phase, _ value: LoginTiming) {
        if next == .unavailable || next == .waiting { reset(); return }
        if next == .locked && phase != .locked { reset() }
        if next == .unlocked { started = nil }
        phase = next
        report.lockToSubmissionMS = value.lockToSubmissionMS
        report.unlockToSubmissionMS = value.unlockToSubmissionMS
        refresh()
    }

    @objc private func start() { startObservation(at: ProcessInfo.processInfo.systemUptime) }
    @objc private func mark(_ button: NSButton) {
        record(button.tag, at: ProcessInfo.processInfo.systemUptime)
    }

    func startObservation(at time: Double) {
        guard phase == .locked, started == nil, time.isFinite else { return }
        started = time
        refresh()
    }

    func record(_ index: Int, at time: Double) {
        guard phase == .locked, let started, Self.stages.indices.contains(index),
              let stamp = LoginTiming.elapsed(started, time), canMark(index),
              stamp >= (Self.stages.compactMap { report[keyPath: $0.1] }.max() ?? 0) else { return }
        report[keyPath: Self.stages[index].1] = stamp
        refresh()
    }

    private func canMark(_ index: Int) -> Bool {
        started != nil && Self.stages[index...].allSatisfy { report[keyPath: $0.1] == nil }
    }

    private func refresh() {
        switch phase {
        case .waiting, .unavailable: status.stringValue = "다음 잠금 통지 대기 중"
        case .locked: status.stringValue = started == nil ? "잠금 화면 · 관찰 가능" : "잠금 화면 · 관찰 중"
        case .unlocked: status.stringValue = "해제 통지 수신"
        }
        func ms(_ value: Int?) -> String { value.map { "\($0) ms" } ?? "—" }
        automatic[0].stringValue = ms(report.lockToSubmissionMS)
        automatic[1].stringValue = ms(report.unlockToSubmissionMS)
        begin.isEnabled = phase == .locked && started == nil
        for (index, stage) in Self.stages.enumerated() {
            buttons[index].isEnabled = canMark(index)
            offsets[index].stringValue = ms(report[keyPath: stage.1])
        }
        save.isEnabled = phase == .unlocked && report != LoginTiming()
    }

    @objc private func export() {
        guard save.isEnabled else { return }
        let current = generation
        let picker = NSSavePanel()
        picker.allowedContentTypes = [.json]
        picker.nameFieldStringValue = "Sill-Login-Timing.json"
        picker.begin { [weak self] result in
            guard let self, self.generation == current, self.save.isEnabled,
                  result == .OK, let url = picker.url else { return }
            do { try JSONEncoder().encode(self.report).write(to: url, options: .atomic) }
            catch { NSAlert(error: error).runModal() }
        }
    }
}
