import AVFoundation
import SwiftUI
import Vision

@MainActor
final class SlideReader: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var active = false
    @Published private(set) var paused = false
    private let synthesizer = AVSpeechSynthesizer()
    private var preparation: Task<Void, Never>?
    private var current: AVSpeechUtterance?
    private var ownsAudioSession = false

    static var arabicVoices: [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.split(separator: "-").first == "ar" && !$0.voiceTraits.contains(.isPersonalVoice)
        }.sorted { lhs, rhs in
            if lhs.quality != rhs.quality { return lhs.quality.rawValue > rhs.quality.rawValue }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    static var bestVoice: AVSpeechSynthesisVoice? {
        let voices = arabicVoices
        let saved = UserDefaults.standard.string(forKey: "Slides.arabicVoiceID")
        return voices.first(where: { $0.identifier == saved }) ?? voices.first
    }

    override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(routeChanged(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
    }

    private var localOutput: Bool {
        let ports = AVAudioSession.sharedInstance().currentRoute.outputs
        return !ports.isEmpty && ports.allSatisfy {
            [.builtInReceiver, .builtInSpeaker, .headphones, .bluetoothA2DP, .bluetoothHFP, .bluetoothLE].contains($0.portType)
        }
    }

    func toggle(_ deck: Deck) {
        if active {
            if current != nil && synthesizer.pauseSpeaking(at: .immediate) {
                paused = true
                active = false
            } else if current == nil { stop() }
            return
        }
        if paused {
            guard localOutput else {
                deck.error = "اختر سماعة رأس أو مكبر الجهاز قبل استئناف القراءة."
                return
            }
            if synthesizer.continueSpeaking() {
                paused = false
                active = true
            }
            return
        }
        guard !deck.busy, let image = deck.image else { return }
        active = true
        preparation = Task {
            do {
                var text = try await deck.visibleText().trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                if text.isEmpty, let pixels = image.cgImage {
                    text = try await Task.detached(priority: .userInitiated) {
                        let request = VNRecognizeTextRequest()
                        request.recognitionLevel = .accurate
                        let supported = try request.supportedRecognitionLanguages()
                        let languages = supported.filter { $0.hasPrefix("ar") }
                        request.recognitionLanguages = languages + supported.filter { $0 == "en-US" }
                        request.usesLanguageCorrection = true
                        try VNImageRequestHandler(cgImage: pixels).perform([request])
                        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
                    }.value
                }
                try Task.checkCancellation()
                guard !text.isEmpty else { throw SlideError("لا يوجد نص قابل للقراءة في هذه الشريحة. جرّب نسخة تحتوي على نص قابل للتحديد.") }
                guard let voice = Self.bestVoice else { throw SlideError("نزّل صوتا عربيا من إعدادات تسهيلات الاستخدام ثم أعد المحاولة.") }
                let audio = AVAudioSession.sharedInstance()
                try audio.setCategory(.playback, mode: .spokenAudio)
                try audio.setActive(true)
                ownsAudioSession = true
                guard localOutput else { throw SlideError("صوت الجهاز موجه إلى مخرج خارجي. اختر سماعة رأس أو مكبر الجهاز للقراءة.") }
                let utterance = AVSpeechUtterance(string: text)
                utterance.voice = voice
                utterance.rate = AVSpeechUtteranceDefaultSpeechRate
                current = utterance
                synthesizer.speak(utterance)
            } catch {
                guard !Task.isCancelled else { return }
                stop()
                deck.error = error.localizedDescription
            }
        }
    }

    func stop() {
        preparation?.cancel()
        preparation = nil
        current = nil
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        finish()
    }

    private func finish() {
        current = nil
        paused = false
        active = false
        if ownsAudioSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            ownsAudioSession = false
        }
    }

    @objc private func routeChanged(_ note: Notification) {
        let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
        Task { @MainActor in
            if (self.active || self.paused) && (reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue || !self.localOutput) { self.stop() }
        }
    }

    @objc private func interrupted(_ note: Notification) {
        guard (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue else { return }
        Task { @MainActor in self.stop() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.current === utterance { self.finish() } }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in if self.current === utterance { self.finish() } }
    }
}

struct ReadControl: View {
    @ObservedObject var reader: SlideReader
    @ObservedObject var deck: Deck

    var body: some View {
        Button {
            reader.toggle(deck)
        } label: {
            Label(reader.active ? "إيقاف مؤقت" : (reader.paused ? "استئناف القراءة" : "قراءة الشريحة"), systemImage: reader.active ? "pause.fill" : "speaker.wave.2.fill")
        }
        .buttonStyle(.bordered)
        .disabled(deck.image == nil || deck.busy)
    }
}
