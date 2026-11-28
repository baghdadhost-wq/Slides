import AppIntents
import UIKit

extension RemoteAction: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "أمر العرض"
    static var caseDisplayRepresentations: [RemoteAction: DisplayRepresentation] = [
        .expandNotes: "تكبير أو تصغير الملف الخاص",
        .expandAudience: "تكبير أو تصغير معاينة الجمهور",
        .bothPrevious: "السابق للجهتين",
        .bothNext: "التالي للجهتين",
        .read: "قراءة الملف الخاص / إيقاف مؤقت / استئناف",
        .audienceNext: "الشريحة التالية للجمهور",
        .audiencePrevious: "الشريحة السابقة للجمهور",
        .notesNext: "الشريحة التالية الخاصة",
        .notesPrevious: "الشريحة السابقة الخاصة",
        .blank: "تعتيم شاشة الجمهور / إظهارها",
        .openNotes: "فتح ملف خاص",
        .linkNotes: "فتح رابط للملف الخاص",
        .openAudience: "فتح ملف للجمهور",
        .linkAudience: "فتح رابط للجمهور",
        .voice: "إعداد صوت القراءة",
        .settings: "تخصيص أزرار الريموت",
    ]
}

struct SendSlideCommand: AppIntent {
    static var title: LocalizedStringResource = "إرسال أمر عرض"
    static var description = IntentDescription("يرسل الأمر من جهاز التحكم المتصل إلى جهاز العرض.")
    static var openAppWhenRun = false
    static var authenticationPolicy: IntentAuthenticationPolicy = .alwaysAllowed

    @Parameter(title: "الأمر") var command: RemoteAction

    @MainActor
    func perform() async throws -> some IntentResult {
        try await runPresentationCommand(command)
        return .result()
    }
}

@MainActor
private func runPresentationCommand(_ command: RemoteAction) async throws {
    let links = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .compactMap { scene -> DeviceLink? in
            let link = scene.windows.compactMap { ($0 as? PresenterWindow)?.outgoingLink }.first
            if scene.activationState == .background { return link?.canControlWhileLocked == true ? link : nil }
            return scene.activationState == .unattached ? nil : link
        }
        .filter { $0.connected && $0.mode == .remote }
    guard links.count == 1, let link = links.first else {
        throw SlideError("افتح جهاز التحكم واتصل بجهاز عرض واحد ثم أعد تشغيل الاختصار.")
    }
    guard await link.sendFromShortcut(command) else { throw SlideError("تعذر إرسال الأمر الآن. حاول مجددا.") }
}

struct DirectRead: AppIntent {
    static var title: LocalizedStringResource = "قراءة الملف الخاص / إيقاف مؤقت / استئناف"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.read)
        return .result()
    }
}

struct DirectAudienceNext: AppIntent {
    static var title: LocalizedStringResource = "الشريحة التالية للجمهور"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.audienceNext)
        return .result()
    }
}

struct DirectAudiencePrevious: AppIntent {
    static var title: LocalizedStringResource = "الشريحة السابقة للجمهور"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.audiencePrevious)
        return .result()
    }
}

struct DirectNotesNext: AppIntent {
    static var title: LocalizedStringResource = "الشريحة التالية الخاصة"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.notesNext)
        return .result()
    }
}

struct DirectNotesPrevious: AppIntent {
    static var title: LocalizedStringResource = "الشريحة السابقة الخاصة"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.notesPrevious)
        return .result()
    }
}

struct DirectBlank: AppIntent {
    static var title: LocalizedStringResource = "تعتيم شاشة الجمهور / إظهارها"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.blank)
        return .result()
    }
}

struct DirectOpenNotes: AppIntent {
    static var title: LocalizedStringResource = "فتح ملف خاص"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.openNotes)
        return .result()
    }
}

struct DirectLinkNotes: AppIntent {
    static var title: LocalizedStringResource = "فتح رابط للملف الخاص"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.linkNotes)
        return .result()
    }
}

struct DirectOpenAudience: AppIntent {
    static var title: LocalizedStringResource = "فتح ملف للجمهور"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.openAudience)
        return .result()
    }
}

struct DirectLinkAudience: AppIntent {
    static var title: LocalizedStringResource = "فتح رابط للجمهور"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.linkAudience)
        return .result()
    }
}

struct DirectVoice: AppIntent {
    static var title: LocalizedStringResource = "إعداد صوت القراءة"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.voice)
        return .result()
    }
}

struct DirectSettings: AppIntent {
    static var title: LocalizedStringResource = "تخصيص أزرار الريموت"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.settings)
        return .result()
    }
}

struct DirectBothNext: AppIntent {
    static var title: LocalizedStringResource = "التالي للجهتين"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.bothNext)
        return .result()
    }
}

struct DirectBothPrevious: AppIntent {
    static var title: LocalizedStringResource = "السابق للجهتين"
    static var openAppWhenRun = false
    @MainActor func perform() async throws -> some IntentResult {
        try await runPresentationCommand(.bothPrevious)
        return .result()
    }
}

struct PresentationShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: DirectBothPrevious(), phrases: ["السابق للجهتين في \(.applicationName)"], shortTitle: "السابق للجهتين", systemImageName: "backward.fill")
        AppShortcut(intent: DirectBothNext(), phrases: ["التالي للجهتين في \(.applicationName)", "التالي للملفين في \(.applicationName)"], shortTitle: "التالي للجهتين", systemImageName: "forward.fill")
        AppShortcut(intent: DirectAudienceNext(), phrases: ["تقديم شريحة الجمهور في \(.applicationName)"], shortTitle: "تقديم شريحة الجمهور", systemImageName: "forward.end.fill")
        AppShortcut(intent: DirectAudiencePrevious(), phrases: ["إرجاع شريحة الجمهور في \(.applicationName)"], shortTitle: "إرجاع شريحة الجمهور", systemImageName: "backward.end.fill")
        AppShortcut(intent: DirectRead(), phrases: ["قراءة أو إيقاف مؤقت في \(.applicationName)"], shortTitle: "قراءة أو إيقاف مؤقت", systemImageName: "speaker.wave.2")
        AppShortcut(intent: DirectNotesNext(), phrases: ["تقديم الشريحة الخاصة في \(.applicationName)"], shortTitle: "تقديم الشريحة الخاصة", systemImageName: "forward.fill")
        AppShortcut(intent: DirectNotesPrevious(), phrases: ["إرجاع الشريحة الخاصة في \(.applicationName)"], shortTitle: "إرجاع الشريحة الخاصة", systemImageName: "backward.fill")
        AppShortcut(intent: DirectBlank(), phrases: ["تعتيم أو إظهار الشاشة في \(.applicationName)"], shortTitle: "تعتيم أو إظهار الشاشة", systemImageName: "display")
    }
}
