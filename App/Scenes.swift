import UIKit
import SwiftUI

@main final class AppDelegate: UIResponder, UIApplicationDelegate {}

@MainActor
final class Session: ObservableObject {
    static let shared = Session()
    let notes = Deck()
    let audience = Deck()
    let reader = SlideReader()

    init() {
        notes.onWillChangeSlide = { [weak self] in self?.reader.stop() }
    }
    @Published var external = Set<String>()
    @Published var blank = false
}

@MainActor
final class PresenterHost: UIHostingController<Console> {
    private var retainedRegistration: AnyObject?
    override var keyCommands: [UIKeyCommand]? {
        let read = UIKeyCommand(input: UIKeyCommand.inputPageDown, modifierFlags: [], action: #selector(toggleRead))
        read.discoverabilityTitle = "قراءة الشريحة الخاصة أو إيقافها"
        read.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [read]
    }
    @objc private func toggleRead() {
        guard presentedViewController == nil, view.window?.windowScene?.activationState == .foregroundActive else { return }
        Session.shared.reader.toggle(Session.shared.notes)
    }
    override func viewDidLoad() {
        super.viewDidLoad()
        #if HAS_SCENE_ACCESSORY
        if #available(iOS 27.0, *) {
            let configuration = UISceneConfiguration()
            configuration.delegateClass = AudienceScene.self
            retainedRegistration = registerSceneAccessory(.externalNonInteractive(sceneConfiguration: configuration))
        }
        #else
        if #available(iOS 27.0, *) {
            let configuration = UISceneConfiguration(name: "Audience", sessionRole: .windowExternalDisplayNonInteractive)
            configuration.delegateClass = AudienceScene.self
            retainedRegistration = SlidesRegisterExternalScene(self, configuration) as AnyObject?
        }
        #endif
    }
}

final class PresenterScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let cover = UIView()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        self.window = window
        cover.backgroundColor = .black
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.rootViewController = PresenterHost(rootView: Console(session: .shared))
        for name in [UIScreen.capturedDidChangeNotification, UIScreen.didConnectNotification, UIScreen.didDisconnectNotification, UIScreen.modeDidChangeNotification, Notification.Name("SlidesOutputChanged")] {
            NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: name, object: nil)
        }
        refresh()
        window.makeKeyAndVisible()
    }

    @objc private func refresh() {
        guard let window, let scene = window.windowScene else { return }
        let builtIn = UIScreen.main
        let unsafe = scene.screen !== builtIn || builtIn.isCaptured || UIScreen.screens.contains { $0.mirrored === builtIn } ||
            (UIScreen.screens.count > 1 && Session.shared.external.isEmpty)
        if unsafe || scene.activationState != .foregroundActive {
            Session.shared.reader.stop()
            cover.frame = window.bounds
            window.addSubview(cover)
        } else { cover.removeFromSuperview() }
    }

    func sceneDidBecomeActive(_ scene: UIScene) { refresh() }
    func sceneWillResignActive(_ scene: UIScene) {
        Session.shared.reader.stop()
        if let window { cover.frame = window.bounds; window.addSubview(cover) }
    }
    func windowScene(_ windowScene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace, interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation, traitCollection previousTraitCollection: UITraitCollection) { refresh() }
    func sceneDidDisconnect(_ scene: UIScene) { NotificationCenter.default.removeObserver(self) }
}

final class AudienceScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .black
        window.rootViewController = UIHostingController(rootView: Audience(session: .shared, deck: Session.shared.audience))
        self.window = window
        window.isHidden = false
        Session.shared.external.insert(session.persistentIdentifier)
        NotificationCenter.default.post(name: Notification.Name("SlidesOutputChanged"), object: nil)
    }
    func sceneDidDisconnect(_ scene: UIScene) {
        Session.shared.external.remove(scene.session.persistentIdentifier)
        window = nil
        NotificationCenter.default.post(name: Notification.Name("SlidesOutputChanged"), object: nil)
    }
}

struct Audience: View {
    @ObservedObject var session: Session
    @ObservedObject var deck: Deck
    var body: some View {
        ZStack {
            Color.black
            if !session.blank, let image = deck.image {
                Image(uiImage: image).resizable().scaledToFit()
            }
        }.ignoresSafeArea().statusBarHidden()
    }
}
