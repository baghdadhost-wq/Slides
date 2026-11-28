import SwiftUI
import MultipeerConnectivity
import CoreBluetooth

// All mutable link state and Core Bluetooth callbacks run on the main queue.
// Multipeer delegates explicitly hop to that queue before touching the UI.
final class DeviceLink: NSObject, ObservableObject {
    enum Mode { case idle, host, remote }
    enum Radio: String, CaseIterable { case wifi = "Wi-Fi", bluetooth = "Bluetooth" }
    @Published private(set) var mode = Mode.idle
    @Published private(set) var radio = Radio.wifi
    @Published private(set) var connected = false
    @Published private(set) var status = ""
    @Published private(set) var hosts: [String: String] = [:]
    @Published private(set) var pin = ""
    @Published private(set) var busy = false
    var editingPhysicalControls = false
    var perform: ((RemoteAction) -> Bool)?
    private var failures = 0
    private var enteredPIN = ""
    private let service = "slides-ctrl"
    private var mc: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?
    private var peers: [String: MCPeerID] = [:]
    private var selected: MCPeerID?
    private let serviceID = CBUUID(string: "68320FB3-6F14-4552-BA60-716EB9600DAB")
    private let commandID = CBUUID(string: "F3AF6EB2-1671-49B8-A857-7D64221D38BB")
    private var peripheralManager: CBPeripheralManager?
    private var central: CBCentralManager?
    private var devices: [String: CBPeripheral] = [:]
    private var device: CBPeripheral?
    private var channel: CBCharacteristic?
    private var authorized: UUID?
    private var resumeCredential: (peer: UUID, pin: String, expiry: Date)?
    private var authenticatedPIN = ""
    private var recovering = false
    var keepsBluetoothSession: Bool {
        radio == .bluetooth && (connected || recovering || (mode == .host && resumeCredential != nil))
    }
    private var subscribed = Set<UUID>()
    private var timeout: DispatchWorkItem?

    private var writeConfirmation: CheckedContinuation<Bool, Never>?
    var canControlWhileLocked: Bool { mode == .remote && connected && radio == .bluetooth }

    @MainActor
    func sendFromShortcut(_ action: RemoteAction) async -> Bool {
        guard canControlWhileLocked else { return send(action) }
        guard !busy, writeConfirmation == nil else { return false }
        return await withCheckedContinuation { continuation in
            writeConfirmation = continuation
            if !send(action) { completeWrite(false) }
        }
    }

    private func completeWrite(_ success: Bool) {
        let pending = writeConfirmation
        writeConfirmation = nil
        pending?.resume(returning: success)
    }

    func start(_ mode: Mode, radio: Radio) {
        stop()
        self.mode = mode
        self.radio = radio
        pin = String(Int.random(in: 100000...999999))
        status = mode == .host ? "بانتظار جهاز التحكم" : "جار البحث عن جهاز العرض…"
        if radio == .bluetooth {
            if mode == .host { peripheralManager = CBPeripheralManager(delegate: self, queue: .main) }
            else { central = CBCentralManager(delegate: self, queue: .main) }
            return
        }
        let peer = MCPeerID(displayName: UIDevice.current.name)
        let session = MCSession(peer: peer, securityIdentity: nil, encryptionPreference: .required)
        mc = session
        session.delegate = self
        if mode == .host {
            let ads = MCNearbyServiceAdvertiser(peer: peer, discoveryInfo: nil, serviceType: service)
            advertiser = ads; ads.delegate = self; ads.startAdvertisingPeer()
        } else {
            let scan = MCNearbyServiceBrowser(peer: peer, serviceType: service)
            browser = scan; scan.delegate = self; scan.startBrowsingForPeers()
        }
    }
    func stop() {
        completeWrite(false)
        cancelTimer()
        advertiser?.stopAdvertisingPeer(); browser?.stopBrowsingForPeers()
        mc?.disconnect()
        if let device, let central, central.state == .poweredOn { central.cancelPeripheralConnection(device) }
        if central?.state == .poweredOn { central?.stopScan() }
        if peripheralManager?.state == .poweredOn { peripheralManager?.stopAdvertising(); peripheralManager?.removeAllServices() }
        advertiser = nil; browser = nil; mc = nil; selected = nil
        central = nil; peripheralManager = nil; device = nil; channel = nil; authorized = nil
        resumeCredential = nil; authenticatedPIN = ""; recovering = false
        peers.removeAll(); devices.removeAll(); hosts.removeAll(); subscribed.removeAll()
        connected = false; busy = false; failures = 0; enteredPIN = ""; pin = ""; mode = .idle; status = ""
    }
    func connect(_ id: String, pin: String) {
        guard mode == .remote, !connected, !busy, pin.count == 6 else { return }
        enteredPIN = pin
        busy = true; status = "جار الاتصال…"
        armTimer()
        if let peer = peers[id], let mc {
            selected = peer
            browser?.invitePeer(peer, to: mc, withContext: Data(pin.utf8), timeout: 15)
        } else if let peripheral = devices[id] {
            device = peripheral; peripheral.delegate = self
            central?.connect(peripheral)
        } else { fail("اختفَى جهاز العرض. أعد البحث.") }
    }
    @discardableResult
    func send(_ action: RemoteAction) -> Bool {
        guard connected, mode == .remote, !busy else { return false }
        let data = Data(action.rawValue.utf8)
        if let mc, let selected {
            do { try mc.send(data, toPeers: [selected], with: .reliable) }
            catch { fail("تعذر إرسال الأمر. أعد الاتصال."); return false }
        } else if let device, let channel {
            busy = true
            device.writeValue(data, for: channel, type: .withResponse)
            armTimer()
        } else { return false }
        return true
    }
    private func valid(_ candidate: String) -> Bool {
        if candidate == pin { failures = 0; return true }
        failures += 1
        if failures >= 5 { pin = String(Int.random(in: 100000...999999)); failures = 0 }
        return false
    }
    private func cancelTimer() { timeout?.cancel(); timeout = nil }
    private func armTimer() {
        cancelTimer()
        let timer = DispatchWorkItem { [weak self] in self?.fail("انتهت مهلة الاتصال. تحقق من الرمز وأعد المحاولة.") }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: timer)
    }
    private func fail(_ message: String) { stop(); status = message }
    private func ready() { recovering = false; cancelTimer(); connected = true; busy = false; status = "متصل" }
}

extension DeviceLink: MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate, MCSessionDelegate {
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peer: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        DispatchQueue.main.async {
            guard self.advertiser === advertiser, self.selected == nil, let context,
                  self.valid(String(decoding: context, as: UTF8.self)) else { invitationHandler(false, nil); return }
            self.selected = peer; self.armTimer()
            invitationHandler(true, self.mc)
        }
    }
    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        DispatchQueue.main.async { if self.advertiser === advertiser { self.fail(error.localizedDescription) } }
    }
    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        DispatchQueue.main.async { if self.browser === browser { self.fail(error.localizedDescription) } }
    }
    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peer: MCPeerID, withDiscoveryInfo info: [String:String]?) {
        DispatchQueue.main.async {
            guard self.browser === browser, !self.peers.values.contains(peer) else { return }
            let id = UUID().uuidString
            self.peers[id] = peer; self.hosts[id] = peer.displayName
        }
    }
    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peer: MCPeerID) {
        DispatchQueue.main.async {
            guard self.browser === browser, let id = self.peers.first(where: { $0.value == peer })?.key else { return }
            self.peers[id] = nil; self.hosts[id] = nil
        }
    }
    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        DispatchQueue.main.async {
            guard self.mc === session, self.selected == peerID else { return }
            if state == .connected { self.ready() }
            if state == .notConnected { self.fail("انتهى الاتصال أو رُفض الرمز. يمكنك بدء اتصال جديد.") }
        }
    }
    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        DispatchQueue.main.async {
            guard self.mc === session, self.selected == peerID, self.mode == .host, session.connectedPeers.contains(peerID),
                  data.count < 64, let action = RemoteAction(rawValue: String(decoding: data, as: UTF8.self)) else { return }
            _ = self.perform?(action)
        }
    }
    func session(_ session: MCSession, didReceive stream: InputStream, withName name: String, fromPeer peerID: MCPeerID) { stream.close() }
    func session(_ session: MCSession, didStartReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName name: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

extension DeviceLink: CBCentralManagerDelegate, CBPeripheralDelegate, CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ manager: CBPeripheralManager) {
        guard peripheralManager === manager else { return }
        guard manager.state == .poweredOn else {
            if manager.state != .unknown && manager.state != .resetting { fail("تحقق من تشغيل البلوتوث وإذن التطبيق.") }
            return
        }
        let ch = CBMutableCharacteristic(type: commandID, properties: [.write, .notify, .notifyEncryptionRequired], value: nil, permissions: [.writeEncryptionRequired])
        let service = CBMutableService(type: serviceID, primary: true)
        service.characteristics = [ch]; manager.add(service)
    }
    func peripheralManager(_ manager: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        guard peripheralManager === manager else { return }
        if let error { fail(error.localizedDescription); return }
        manager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [serviceID], CBAdvertisementDataLocalNameKey: UIDevice.current.name])
    }
    func peripheralManagerDidStartAdvertising(_ manager: CBPeripheralManager, error: Error?) {
        if peripheralManager === manager, let error { fail(error.localizedDescription) }
    }
    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic) {
        if peripheralManager === manager { subscribed.insert(central.identifier) }
    }
    func peripheralManager(_ manager: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic) {
        guard peripheralManager === manager else { return }
        subscribed.remove(central.identifier)
        if authorized == central.identifier {
            resumeCredential = (central.identifier, authenticatedPIN, Date().addingTimeInterval(90))
            authorized = nil; connected = false
            pin = String(Int.random(in: 100000...999999))
            status = "بانتظار عودة جهاز التحكم"
        }
    }
    func peripheralManager(_ manager: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        guard let request = requests.first else { return }
        guard peripheralManager === manager, requests.count == 1, request.offset == 0,
              request.characteristic.uuid == commandID, let data = request.value, data.count <= 64,
              subscribed.contains(request.central.identifier) else { manager.respond(to: request, withResult: .requestNotSupported); return }
        let message = String(decoding: data, as: UTF8.self)
        let supplied = String(message.dropFirst())
        let resume = resumeCredential.map { $0.peer == request.central.identifier && $0.expiry > Date() && $0.pin == supplied } ?? false
        if message.hasPrefix("#"), (authorized == nil || authorized == request.central.identifier),
           (resume || valid(supplied) || (authorized == request.central.identifier && authenticatedPIN == supplied)) {
            resumeCredential = nil; authenticatedPIN = supplied
            authorized = request.central.identifier; ready()
            manager.respond(to: request, withResult: .success)
        } else if authorized == request.central.identifier, let action = RemoteAction(rawValue: message), perform?(action) == true {
            manager.respond(to: request, withResult: .success)
        } else { manager.respond(to: request, withResult: .insufficientAuthorization) }
    }
    func centralManagerDidUpdateState(_ manager: CBCentralManager) {
        guard central === manager else { return }
        if manager.state == .poweredOn { manager.scanForPeripherals(withServices: [serviceID]) }
        else if manager.state != .unknown && manager.state != .resetting { fail("تحقق من تشغيل البلوتوث وإذن التطبيق.") }
    }
    func centralManager(_ manager: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager else { return }
        let id = peripheral.identifier.uuidString
        devices[id] = peripheral; hosts[id] = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "Slides"
    }
    func centralManager(_ manager: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard central === manager, device === peripheral else { return }
        manager.stopScan()
        peripheral.discoverServices([serviceID])
    }
    func centralManager(_ manager: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if central === manager, device === peripheral { fail(error?.localizedDescription ?? "تعذر الاتصال.") }
    }
    func centralManager(_ manager: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard central === manager, device === peripheral else { return }
        guard connected || recovering else { fail("انقطع اتصال البلوتوث أثناء الاقتران."); return }
        completeWrite(false); cancelTimer()
        connected = false; recovering = true; busy = true; channel = nil
        status = "جار استعادة اتصال الريموت…"
        manager.connect(peripheral)
        let timer = DispatchWorkItem { [weak self] in self?.fail("تعذرت استعادة الاتصال. أعد الاقتران.") }
        timeout = timer
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: timer)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard device === peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceID }) else { fail("خدمة التحكم غير متاحة."); return }
        peripheral.discoverCharacteristics([commandID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard device === peripheral else { return }
        guard error == nil, let value = service.characteristics?.first(where: { $0.uuid == commandID }) else { fail("تعذر تجهيز أزرار التحكم."); return }
        channel = value; peripheral.setNotifyValue(true, for: value)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral else { return }
        guard error == nil, characteristic.isNotifying else { fail("تعذر إقران البلوتوث."); return }
        peripheral.writeValue(Data(("#" + enteredPIN).utf8), for: characteristic, type: .withResponse)
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard device === peripheral else { return }
        cancelTimer()
        if let error {
            if connected { busy = false; status = "تعذر تنفيذ الأمر على جهاز العرض." }
            else { fail("تعذر الاقتران. تحقق من الرمز. " + error.localizedDescription) }
        } else { ready() }
        completeWrite(error == nil)
    }
}
