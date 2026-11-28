import SwiftUI
import UIKit
import Combine
import GameController

enum RemoteAction: String, CaseIterable {
    case expandNotes, expandAudience, bothNext, bothPrevious, read, audienceNext, audiencePrevious, notesNext, notesPrevious, blank
    case openNotes, linkNotes, openAudience, linkAudience, voice, settings

    var title: String {
        switch self {
        case .expandNotes: return "تكبير أو تصغير الملف الخاص"
        case .expandAudience: return "تكبير أو تصغير معاينة الجمهور"
        case .bothNext: return "التالي للجهتين"
        case .bothPrevious: return "السابق للجهتين"
        case .read: return "قراءة الملف الخاص / إيقاف مؤقت / استئناف"
        case .audienceNext: return "الشريحة التالية للجمهور"
        case .audiencePrevious: return "الشريحة السابقة للجمهور"
        case .notesNext: return "الشريحة التالية الخاصة"
        case .notesPrevious: return "الشريحة السابقة الخاصة"
        case .blank: return "تعتيم شاشة الجمهور / إظهارها"
        case .openNotes: return "فتح ملف خاص"
        case .linkNotes: return "فتح رابط للملف الخاص"
        case .openAudience: return "فتح ملف للجمهور"
        case .linkAudience: return "فتح رابط للجمهور"
        case .voice: return "إعداد صوت القراءة"
        case .settings: return "تخصيص أزرار الريموت"
        }
    }
}

struct RemoteKey: Codable, Equatable {
    let code: Int
    var modifiers: Int = 0
    let label: String

    init(code: Int, label: String) {
        self.code = code
        self.label = label
    }
    init?(_ key: UIKey) {
        code = key.keyCode.rawValue
        // Ignore individual modifier keys while waiting for a chord.
        guard !(224...231).contains(code), code > 3 else { return nil }
        let flags = key.modifierFlags.intersection([.shift, .control, .alternate, .command])
        modifiers = flags.rawValue
        let names = [40: "Return", 41: "Esc", 42: "Backspace", 43: "Tab", 44: "Space",
                     74: "Home", 75: "Page Up", 76: "Delete", 77: "End", 78: "Page Down",
                     79: "→", 80: "←", 81: "↓", 82: "↑"]
        let value = key.charactersIgnoringModifiers
        let plain = names[code] ?? ((58...69).contains(code) ? "F" + String(code - 57) :
            (value.isEmpty || value.unicodeScalars.contains { $0.value >= 0xF700 && $0.value <= 0xF8FF } ? "HID " + String(code) : value.uppercased()))
        let prefix = [(UIKeyModifierFlags.command,"⌘"), (.control,"⌃"), (.alternate,"⌥"), (.shift,"⇧")]
            .filter { flags.contains($0.0) }.map { $0.1 }.joined()
        label = prefix + plain
    }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.code == rhs.code && lhs.modifiers == rhs.modifiers && (lhs.code != -1 || lhs.label == rhs.label) }
}

@MainActor
final class RemoteBindings: ObservableObject {
    @Published private(set) var keys: [String: [RemoteKey]]
    @Published var learning: RemoteAction?
    private let storage = "Slides.remoteBindings.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: storage),
           let saved = try? JSONDecoder().decode([String: [RemoteKey]].self, from: data) {
            keys = saved
        } else {
            keys = [RemoteAction.read.rawValue: [RemoteKey(code: 44, label: "Space"), RemoteKey(code: 78, label: "Page Down")]]
        }
    }
    func attachControllers() {
        NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { note in
            guard let controller = note.object as? GCController else { return }
            Task { @MainActor in self.attach(controller) }
        }
        GCController.controllers().forEach(attach)
    }

    private func attach(_ controller: GCController) {
        let profile = controller.physicalInputProfile
        var buttons = profile.buttons
        for (name, pad) in profile.dpads {
            for (direction, input) in [("↑", pad.up), ("↓", pad.down), ("←", pad.left), ("→", pad.right)] {
                buttons[name + " " + direction] = input
            }
        }
        for (name, button) in buttons {
            button.pressedChangedHandler = { _, _, pressed in
                guard pressed else { return }
                Task { @MainActor in
                    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow as? PresenterWindow }
                        .first { $0.allowsRemote }
                    _ = window?.handle(RemoteKey(code: -1, label: name))
                }
            }
        }
    }

    func action(for key: RemoteKey) -> RemoteAction? {
        RemoteAction.allCases.first { keys[$0.rawValue]?.contains(key) == true }
    }
    func assign(_ key: RemoteKey, to action: RemoteAction) {
        var next = keys
        if let previous = self.action(for: key) {
            next[previous.rawValue]?.removeAll { $0 == key }
        }
        next[action.rawValue] = [key]
        save(next)
        learning = nil
    }
    func clear(_ action: RemoteAction) {
        var next = keys
        next.removeValue(forKey: action.rawValue)
        save(next)
        if learning == action { learning = nil }
    }
    private func save(_ next: [String: [RemoteKey]]) {
        keys = next
        if let data = try? JSONEncoder().encode(next) { UserDefaults.standard.set(data, forKey: storage) }
    }
}

// Intercept HID events at the presenter window, including the learning sheet.
// Unassigned keys and normal typing in presented editors keep their usual behavior.
final class PresenterWindow: UIWindow {
    let commands = PassthroughSubject<RemoteAction, Never>()
    weak var outgoingLink: DeviceLink?
    var allowsRemote = false { didSet { if !allowsRemote { held.removeAll() } } }
    private var held = Set<Int>()
    func handle(_ input: RemoteKey) -> Bool {
        guard allowsRemote else { return false }
        let remote = Session.shared.remote
        if let action = remote.learning {
            remote.assign(input, to: action)
        } else if let link = outgoingLink, link.mode == .remote {
            guard link.connected, !link.editingPhysicalControls, let action = remote.action(for: input) else { return false }
            _ = link.send(action)
        } else if Bundle.main.object(forInfoDictionaryKey: "SlidesMode") as? String != "remote", rootViewController?.presentedViewController == nil, let action = remote.action(for: input) {
            commands.send(action)
        } else { return false }
        return true
    }
    override func sendEvent(_ event: UIEvent) {
        guard event.type == .presses, let presses = (event as? UIPressesEvent)?.allPresses else {
            super.sendEvent(event); return
        }
        var consumed = false
        for press in presses {
            guard let key = press.key else { continue }
            let code = key.keyCode.rawValue
            if press.phase == .ended || press.phase == .cancelled {
                if held.remove(code) != nil { consumed = true }
                continue
            }
            if held.contains(code) { consumed = true; continue }
            guard allowsRemote, press.phase == .began, let input = RemoteKey(key) else { continue }
            guard handle(input) else { continue }
            held.insert(code)
            consumed = true
        }
        if !consumed { super.sendEvent(event) }
    }
}

struct RemoteSetup: View {
    @ObservedObject var bindings: RemoteBindings
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("اختر الأمر ثم اضغط زر الجهاز الخارجي. إذا كان الزر مرتبطا بأمر آخر سينتقل إلى الأمر الجديد.")
                }
                ForEach(RemoteAction.allCases, id: \.self) { action in
                    let names = bindings.keys[action.rawValue, default: []].map(\.label)
                    HStack {
                        Button { bindings.learning = bindings.learning == action ? nil : action } label: {
                            VStack(alignment: .leading) {
                                Text(action.title)
                                Text(bindings.learning == action ? "اضغط زر الريموت الآن… أو المس للإلغاء" :
                                        (names.isEmpty ? "غير مخصص" : names.joined(separator: " / ")))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.buttonStyle(.borderless)
                        if !names.isEmpty {
                            Button(role: .destructive) { bindings.clear(action) } label: {
                                Image(systemName: "trash")
                            }.buttonStyle(.borderless).accessibilityLabel("حذف تخصيص " + action.title)
                        }
                    }
                }
            }.navigationTitle("أزرار الريموت")
                .toolbar { Button("تم") { bindings.learning = nil; dismiss() } }
        }.environment(\.layoutDirection, .rightToLeft)
            .onDisappear { bindings.learning = nil }
    }
}
