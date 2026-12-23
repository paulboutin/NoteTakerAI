import AppKit

/// Fixed-width icon only. Animation runs during capture and never while idle.
@MainActor
final class MenuBarIndicator {
    enum Style: Equatable { case idle, speech, recording }
    private let button: NSStatusBarButton
    var activity: SpeechActivity
    private let idle = MenuBarIndicator.image(style: .idle)
    private let speech = MenuBarIndicator.image(style: .speech)
    private let listening = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Dictating in the background")!
    private let speaking = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Hearing speech")!
        .withSymbolConfiguration(.init(paletteColors: [.systemOrange]))!
    private let recordingFrames = (0..<12).map { index in
        MenuBarIndicator.image(style: .recording, pulse: 0.5 + 0.5 * sin(Double(index) / 12 * 2 * .pi))
    }
    private var timer: Timer?
    private var recording = false, dictating = false, hadSpeech = false
    private var background = false
    private var blinkBegan = 0.0

    init(button: NSStatusBarButton, activity: SpeechActivity) {
        self.button = button; self.activity = activity
        button.title = ""; button.imagePosition = .imageOnly
        button.contentTintColor = nil; button.image = idle
    }
    func update(recording: Bool, dictating: Bool, background: Bool, description: String) {
        self.recording = recording; self.dictating = dictating; self.background = background
        button.title = ""
        if button.toolTip != description {
            button.toolTip = description
            button.setAccessibilityLabel(description)
        }
        if recording || dictating {
            if timer == nil {
                let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                    Task { @MainActor in self?.drawFrame() }
                }
                timer.tolerance = 0.025
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
            drawFrame()
        } else {
            timer?.invalidate(); timer = nil; hadSpeech = false
            show(idle)
        }
    }
    private func drawFrame() {
        let now = ProcessInfo.processInfo.systemUptime
        if recording {
            let index = Int(now.truncatingRemainder(dividingBy: 1.2) / 1.2 * Double(recordingFrames.count))
            show(recordingFrames[min(index, recordingFrames.count - 1)])
            hadSpeech = false
        } else if dictating {
            let hearsSpeech = activity.isRecent(at: now)
            if hearsSpeech && !hadSpeech { blinkBegan = now }
            hadSpeech = hearsSpeech
            let lit = hearsSpeech && (now - blinkBegan).truncatingRemainder(dividingBy: 0.8) < 0.5
            if background { show(lit ? speaking : listening) }
            else { show(lit ? speech : idle) }
        }
    }
    private func show(_ image: NSImage) {
        if button.image !== image { button.image = image }
    }

    static func image(style: Style, pulse: Double = 1) -> NSImage {
        let base = NSImage(systemSymbolName: "waveform", accessibilityDescription: "NoteTakerAI")!
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .regular))!
        let symbol = style == .idle ? base : base.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.systemOrange]))!
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            symbol.draw(in: NSRect(x: 1, y: 1, width: 16, height: 16))
            if style == .recording {
                let dot = NSBezierPath(ovalIn: NSRect(x: 12.5, y: 12.5, width: 5, height: 5))
                NSColor.windowBackgroundColor.setFill(); dot.fill()
                NSColor.systemRed.withAlphaComponent(0.3 + 0.7 * max(0, min(1, pulse))).setFill()
                dot.fill()
            }
            return true
        }
        image.isTemplate = style == .idle
        return image
    }
}
