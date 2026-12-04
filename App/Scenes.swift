import UIKit
import SwiftUI
import GoogleCast

@main final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        if Bundle.main.object(forInfoDictionaryKey: "SlidesMode") as? String != "remote" {
            let criteria = GCKDiscoveryCriteria(applicationID: kGCKDefaultMediaReceiverApplicationID)
            GCKCastContext.setSharedInstanceWith(GCKCastOptions(discoveryCriteria: criteria))
        }
        return true
    }
}

@MainActor
final class Session: ObservableObject {
    static let shared = Session()
    lazy var broadcast = AudienceBroadcast(session: self)
    let notes = Deck()
    let audience = Deck()
    let reader = SlideReader()
    let remote = RemoteBindings()

    init() {
        remote.attachControllers()
        notes.onWillChangeSlide = { [weak self] in self?.reader.stop() }
    }
    @Published var external = Set<String>()
    @Published var blank = false
}

@MainActor
final class PresenterHost: UIHostingController<Console> {
    private var retainedRegistration: AnyObject?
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
    private static var activePresenterScenes = Set<String>()
    private func updateDisplayPower(_ scene: UIScene, active: Bool) {
        guard Bundle.main.object(forInfoDictionaryKey: "SlidesMode") as? String != "remote" else { return }
        let id = scene.session.persistentIdentifier
        if active { Self.activePresenterScenes.insert(id) } else { Self.activePresenterScenes.remove(id) }
        UIApplication.shared.isIdleTimerDisabled = !Self.activePresenterScenes.isEmpty
    }
    private let cover = UIView()
    private let link = DeviceLink()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = PresenterWindow(windowScene: scene)
        self.window = window
        window.outgoingLink = link
        cover.backgroundColor = .black
        cover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let companion = Bundle.main.object(forInfoDictionaryKey: "SlidesMode") as? String == "remote"
        if companion {
            window.rootViewController = UIHostingController(rootView: DeviceLinkView(link: link, companion: true))
        } else {
            window.rootViewController = PresenterHost(rootView: Console(session: .shared, commands: window.commands, link: link))
            link.perform = { [weak window] action in
                guard let window, window.allowsRemote, window.rootViewController?.presentedViewController == nil else { return false }
                window.commands.send(action)
                return true
            }
        }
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
            (window as? PresenterWindow)?.allowsRemote = false
            cover.frame = window.bounds
            window.addSubview(cover)
        } else { cover.removeFromSuperview(); (window as? PresenterWindow)?.allowsRemote = true }
    }

    func sceneDidBecomeActive(_ scene: UIScene) { updateDisplayPower(scene, active: true); refresh() }
    func sceneWillResignActive(_ scene: UIScene) {
        updateDisplayPower(scene, active: false)
        Session.shared.reader.stop()
        (window as? PresenterWindow)?.allowsRemote = false
        if let window { cover.frame = window.bounds; window.addSubview(cover) }
    }
    func windowScene(_ windowScene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace, interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation, traitCollection previousTraitCollection: UITraitCollection) { refresh() }
    func sceneDidEnterBackground(_ scene: UIScene) {
        if !link.keepsBluetoothSession && link.mode != .idle { link.stop() }
    }
    func sceneDidDisconnect(_ scene: UIScene) { updateDisplayPower(scene, active: false); link.stop(); NotificationCenter.default.removeObserver(self) }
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
