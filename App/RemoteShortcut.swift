import AppIntents
import UIKit

extension RemoteAction: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "أمر العرض"
    static var caseDisplayRepresentations: [RemoteAction: DisplayRepresentation] = [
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
        return .result()
    }
}
