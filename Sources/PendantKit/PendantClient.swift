import Synchronization
import Combine
import CoreBluetooth
import Foundation

public struct PendantCandidate: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int

    public init(id: UUID, name: String, rssi: Int) {
        self.id = id
        self.name = name
        self.rssi = rssi
    }
}

public enum PendantClientState: String, Sendable {
    case disabled
    case bluetoothUnavailable
    case unauthorized
    case disconnected
    case scanning
    case connecting
    case discoveringServices
    case ready
}

/// CoreBluetooth transport with a serial receive queue for the non-destructive protocol subset.
/// Bluetooth is initialized only after `enable()` so permission is deferred.
@MainActor
public final class PendantClient: NSObject, ObservableObject {
    @Published public private(set) var state: PendantClientState = .disabled
    @Published public private(set) var candidates: [PendantCandidate] = []
    @Published public private(set) var connectedName: String?
    @Published public private(set) var batteryPercent: Int?
    @Published public private(set) var lastEvent = "Bluetooth is disabled"
    /// True when the last connection failed because the Mac and the pendant disagree about their pairing,
    /// for example after the pendant was reset. Only removing the pendant under System Settings > Bluetooth
    /// fixes it; an app cannot remove a pairing itself.
    @Published public private(set) var needsPairingReset = false
    @Published public private(set) var lastPayloadByteCount: Int?
    public private(set) var storedPageCount = 0
    /// The pendant's own report: pages used, and whether it is listening or recording.
    @Published public private(set) var deviceStatus: PendantDeviceStatus?
    /// Pages received since the current sync began, and how many of them were not already stored.
    public private(set) var syncPagesReceived = 0
    public private(set) var syncPagesNew = 0
    /// Pages the pendant sent flagged as unreadable (no data, error code set) during this sync. They are skipped,
    /// not counted as failures, so they do not stop the pendant from being freed up to the last stored page.
    public private(set) var syncPagesFlagged = 0
    /// How many pages the last `freeSyncedPages` told the pendant to delete, and when.
    /// Why the last `freeSyncedPages` freed nothing, if it did not.
    @Published public private(set) var lastFreeSkipReason: String?
    @Published public private(set) var lastFreed: (count: Int, at: Date)?
    @Published public private(set) var pageVaultError: String?
    private var pageStoreFailureCount = 0
    private var ackTracker = StoredPageAckTracker()
    /// True once no new page has arrived for `idleThreshold`, suggesting the pendant has
    /// finished streaming its stored backlog. The device sends no explicit "done" signal.
    @Published public private(set) var isSyncIdle = false

    public var onPayload: ((Data) -> Void)?

    private static let rememberedPeripheralKey = "LessLimitless.rememberedPeripheral"
    private let defaults: UserDefaults
    // The main actor selects the active characteristic. Late callbacks from an old
    // connection must never contribute fragments to a new page with the same index.
    private nonisolated let fragments = Mutex((source: Optional<ObjectIdentifier>.none, buffer: FragmentBuffer()))
    private let bluetoothQueue = DispatchQueue(label: "app.lesslimitless.bluetooth", qos: .userInitiated)
    private var transfer = PendantTransferMetrics()
    private var lastProgress = -Double.infinity
    public var transferRate: Double? { transfer.pagesPerSecond }
    public var averageIngestMilliseconds: Double? { transfer.averageIngestMilliseconds }
    private var central: CBCentralManager?
    private var discovered: [UUID: CBPeripheral] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var controlCharacteristic: CBCharacteristic?
    private var dataCharacteristic: CBCharacteristic?
    private var batteryCharacteristic: CBCharacteristic?
    private var syncGate = PendantSyncGate()
    private var dataNotificationsReady = false
    private var bootstrapSent = false
    private var bootstrapWriteSucceeded = false
    private var bootstrapEncryptionRetryCount = 0
    // Bonding needs the user to accept macOS's pairing prompt, so retries are spaced
    // out (see `bootstrapRetryDelay`) to cover roughly half a minute.
    private static let maximumBootstrapEncryptionRetries = 15
    private static let bootstrapRetryDelay: Duration = .seconds(2)
    private var outboundQueue: [Data] = []
    private var writeInFlight = false
    private var messageIndex: UInt32 = 0
    private var pageIngestor: PendantPageIngestor?
    private var idleDetectionTask: Task<Void, Never>?
    private static let idleThreshold: TimeInterval = 3
    private var enabled = false

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
    }

    public func enable() {
        guard !enabled else {
            if central?.state == .poweredOn { scan() }
            return
        }
        enabled = true
        initializePageVaultIfNeeded()
        state = .disconnected
        lastEvent = "Starting Bluetooth"
        central = CBCentralManager(delegate: self, queue: bluetoothQueue)
    }

    public func disable() {
        enabled = false
        central?.stopScan()
        if let connectedPeripheral { central?.cancelPeripheralConnection(connectedPeripheral) }
        clearConnection()
        candidates = []
        state = .disabled
        lastEvent = "Bluetooth is disabled"
    }

    public func scan() {
        guard enabled, let central, central.state == .poweredOn else { return }
        candidates = []
        discovered = [:]
        state = .scanning
        needsPairingReset = false
        lastEvent = "Scanning for pendants"
        central.scanForPeripherals(
            withServices: [CBUUID(string: PendantUUIDs.audioService)],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    public func connect(to identifier: UUID) {
        bootstrapEncryptionRetryCount = 0
        pageStoreFailureCount = 0
        pageVaultError = nil
        ackTracker = StoredPageAckTracker()
        guard state == .scanning || state == .disconnected else {
            lastEvent = "A pendant connection is already in progress"
            return
        }
        guard enabled, let central, central.state == .poweredOn else { return }
        let peripheral = discovered[identifier]
            ?? central.retrievePeripherals(withIdentifiers: [identifier]).first
        guard let peripheral else {
            lastEvent = "That pendant is no longer available; scan again"
            return
        }
        central.stopScan()
        connectedPeripheral = peripheral
        peripheral.delegate = self
        state = .connecting
        needsPairingReset = false
        lastEvent = "Connecting to \(peripheral.name ?? "Pendant")"
        central.connect(peripheral, options: nil)
    }

    public func disconnect() {
        guard let connectedPeripheral else { return }
        central?.cancelPeripheralConnection(connectedPeripheral)
        idleDetectionTask?.cancel()
        idleDetectionTask = nil
        isSyncIdle = false
    }

    /// Resets the idle countdown; call whenever a page arrives or a sync begins.
    private func restartIdleDetection() {
        if isSyncIdle { isSyncIdle = false }
        idleDetectionTask?.cancel()
        idleDetectionTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.idleThreshold * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.isSyncIdle = true
        }
    }

    public func forgetPendant() {
        disconnect()
        defaults.removeObject(forKey: Self.rememberedPeripheralKey)
        lastEvent = "Forgot remembered pendant"
    }

    private func initializePageVaultIfNeeded() {
        guard pageIngestor == nil else { return }
        do {
            let appSupport = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let root = appSupport
                .appendingPathComponent("LessLimitless", isDirectory: true)
                .appendingPathComponent("RawPageVault", isDirectory: true)
            let ingestor = try PendantPageIngestor(rootURL: root)
            pageIngestor = ingestor
            Task { [weak self] in
                let count = await ingestor.recordCount()
                guard let self, self.pageIngestor === ingestor else { return }
                self.objectWillChange.send()
                self.storedPageCount = count
            }
        } catch {
            pageVaultError = "Could not initialize local page vault"
        }
    }

    public func requestDeviceInfo() { send(.getDeviceInfo) }
    public func requestDeviceStatus() { send(.getDeviceStatus) }

    public func synchronizeClock(date: Date = Date()) {
        send(.setCurrentTime(millisecondsSince1970: Int64(date.timeIntervalSince1970 * 1_000)))
    }

    /// Starts a read-only batch transfer. It does not ACK or erase device data.
    public func requestStoredPages() {
        send(.downloadFlashPages(batch: true, realTime: false))
    }

    /// Requests the stored pages and returns once the stream goes quiet or the
    /// connection drops. The pendant sends no "done" signal, so this is idle
    /// detection: ponytail: a pendant slower than `idleThreshold` to start streaming
    /// returns early; syncing again picks up the rest.
    public func readStoredPagesUntilIdle() async {
        ackTracker = StoredPageAckTracker()
        syncPagesReceived = 0
        syncPagesNew = 0
        syncPagesFlagged = 0
        transfer = PendantTransferMetrics()
        lastProgress = -.infinity
        syncGate = PendantSyncGate()
        objectWillChange.send()
        defer { objectWillChange.send() }
        let started = Date()
        requestDeviceStatus()
        requestStoredPages()
        restartIdleDetection()
        // A listening pendant keeps sending, so quiet alone may never come: also stop once everything it
        // held at the start has arrived, or after a hard time limit. Pages written meanwhile stay in the
        // vault and are imported by the next sync.
        while state == .ready, !Task.isCancelled {
            if let done = syncGate.finish(pagesReceived: syncPagesReceived + syncPagesFlagged, elapsed: Date().timeIntervalSince(started), isIdle: isSyncIdle) {
                if done == .timedOut { lastEvent = "Stopped reading after a long time; the rest will come with the next sync" }
                break
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
    }

    /// Re-reads how many pages the vault holds, e.g. after a recording and its pages were deleted.
    public func refreshStoredPageCount() async {
        if let ingestor = pageIngestor {
            let count = await ingestor.recordCount()
            objectWillChange.send()
            storedPageCount = count
        }
    }

    /// Tells the pendant to free the flash pages this download stored in the vault, up
    /// to the last page of an unbroken ascending run (see `StoredPageAckTracker`).
    /// Pages after a failure, or everything if pages arrived out of order, stay on the
    /// pendant for the next sync. Returns the number of pages freed.
    @discardableResult
    public func freeSyncedPages() -> Int {
        guard let index = ackTracker.ackIndex, index <= UInt64(UInt32.max), ackTracker.storedCount > 0 else {
            lastFreeSkipReason = ackTracker.blockReason ?? (ackTracker.storedCount == 0 ? "no pages were received" : "no usable page index")
            lastEvent = "Nothing was safe to free on the pendant: \(lastFreeSkipReason ?? "")"
            return 0
        }
        // The pages are on disk; make the list that names them durable too before the pendant forgets them.
        do { try pageIngestor?.flush() } catch {
            lastFreeSkipReason = "the list of stored pages could not be saved"
            lastEvent = "Could not save the list of stored pages, so nothing was freed on the pendant"
            return 0
        }
        let count = ackTracker.storedCount
        lastFreeSkipReason = nil
        send(.deleteFlashPages(olderThanOrEqualToIndex: UInt32(index)))
        requestDeviceStatus()   // so the storage line shows the result
        ackTracker = StoredPageAckTracker()
        lastEvent = "Freed \(count) synced page(s) on the pendant"
        lastFreed = (count, Date())
        return count
    }

    private func send(_ command: PendantCommand) {
        guard state == .ready,
              let peripheral = connectedPeripheral,
              controlCharacteristic != nil else {
            lastEvent = "Pendant is not ready"
            return
        }
        let index = nextMessageIndex()
        let payload = PendantWire.encodeApplicationCommand(command, requestID: index &+ 1)
        do {
            let fragments = try PendantWire.encodeFragments(
                payload: payload,
                messageIndex: index,
                maximumWriteLength: peripheral.maximumWriteValueLength(for: .withResponse)
            )
            outboundQueue.append(contentsOf: fragments)
            writeNextFragmentIfPossible()
            lastEvent = "Queued \(String(describing: command))"
        } catch {
            lastEvent = "Could not encode command: \(error.localizedDescription)"
        }
    }

    private func nextMessageIndex() -> UInt32 {
        let current = messageIndex
        messageIndex &+= 1
        return current
    }

    private func restoreOrScan() {
        guard let raw = defaults.string(forKey: Self.rememberedPeripheralKey),
              let identifier = UUID(uuidString: raw),
              let peripheral = central?.retrievePeripherals(withIdentifiers: [identifier]).first else {
            scan()
            return
        }
        discovered[identifier] = peripheral
        candidates = [PendantCandidate(
            id: identifier,
            name: peripheral.name ?? "Remembered Pendant",
            rssi: 0
        )]
        connect(to: identifier)
    }

    private func becomeReadyIfPossible() {
        guard state != .ready,
              controlCharacteristic != nil,
              dataCharacteristic != nil,
              dataNotificationsReady,
              bootstrapWriteSucceeded else { return }
        state = .ready
        lastEvent = "Pendant is ready"
        defaults.set(connectedPeripheral?.identifier.uuidString, forKey: Self.rememberedPeripheralKey)
        restartIdleDetection()
        requestDeviceInfo()
        requestDeviceStatus()
    }

    /// The encrypted control write prompts macOS to bond on first use.
    private func triggerPairingIfPossible() {
        guard !bootstrapSent,
              let peripheral = connectedPeripheral,
              controlCharacteristic != nil else { return }
        bootstrapSent = true
        let index = nextMessageIndex()
        let command = PendantWire.encodeApplicationCommand(
            .setCurrentTime(millisecondsSince1970: Int64(Date().timeIntervalSince1970 * 1_000)),
            requestID: index &+ 1
        )
        do {
            let fragments = try PendantWire.encodeFragments(
                payload: command,
                messageIndex: index,
                maximumWriteLength: peripheral.maximumWriteValueLength(for: .withResponse)
            )
            outboundQueue.append(contentsOf: fragments)
            writeNextFragmentIfPossible()
            lastEvent = "Waiting for pendant pairing"
        } catch {
            failConnection("Could not prepare the pairing command")
        }
    }

    /// `.withResponse` permits only one logical write at a time. Advance the
    /// queue from `didWriteValueFor` so a failed fragment stops the command.
    private func writeNextFragmentIfPossible() {
        guard !writeInFlight,
              !outboundQueue.isEmpty,
              let peripheral = connectedPeripheral,
              let characteristic = controlCharacteristic else { return }
        writeInFlight = true
        peripheral.writeValue(outboundQueue.removeFirst(), for: characteristic, type: .withResponse)
    }

    private func clearConnection() {
        connectedPeripheral = nil
        deviceStatus = nil
        controlCharacteristic = nil
        dataCharacteristic = nil
        batteryCharacteristic = nil
        dataNotificationsReady = false
        bootstrapSent = false
        bootstrapWriteSucceeded = false
        outboundQueue = []
        writeInFlight = false
        connectedName = nil
        batteryPercent = nil
        lastPayloadByteCount = nil
        idleDetectionTask?.cancel()
        idleDetectionTask = nil
        isSyncIdle = false
        fragments.withLock { $0 = (nil, FragmentBuffer()) }
    }

    private func failConnection(_ message: String) {
        if let connectedPeripheral { central?.cancelPeripheralConnection(connectedPeripheral) }
        clearConnection()
        state = enabled ? .disconnected : .disabled
        lastEvent = message
    }

    private func isCurrent(_ peripheral: CBPeripheral) -> Bool {
        enabled && connectedPeripheral === peripheral
    }
}

extension PendantClient: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            guard self.central === central, self.enabled else { return }
            switch central.state {
            case .poweredOn:
                self.state = .disconnected
                self.lastEvent = "Bluetooth is available"
                self.restoreOrScan()
            case .unauthorized:
                self.state = .unauthorized
                self.lastEvent = "Bluetooth permission is required"
            case .unsupported, .poweredOff:
                self.state = .bluetoothUnavailable
                self.lastEvent = "Bluetooth is unavailable"
            case .resetting, .unknown:
                self.state = .bluetoothUnavailable
                self.lastEvent = "Bluetooth is not ready"
            @unknown default:
                self.state = .bluetoothUnavailable
                self.lastEvent = "Unknown Bluetooth state"
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let identifier = peripheral.identifier
        let name = peripheral.name
            ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
            ?? "Pendant"
        let strength = RSSI.intValue
        Task { @MainActor in
            guard self.central === central, self.enabled, self.state == .scanning else { return }
            self.discovered[identifier] = peripheral
            let candidate = PendantCandidate(id: identifier, name: name, rssi: strength)
            self.candidates.removeAll { $0.id == identifier }
            self.candidates.append(candidate)
            self.candidates.sort { $0.rssi > $1.rssi }
            self.lastEvent = "Found \(self.candidates.count) pendant\(self.candidates.count == 1 ? "" : "s")"
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            guard self.central === central, self.isCurrent(peripheral) else { return }
            self.connectedName = peripheral.name ?? "Pendant"
            self.state = .discoveringServices
            self.lastEvent = "Discovering pendant services"
            peripheral.discoverServices([
                CBUUID(string: PendantUUIDs.audioService),
                CBUUID(string: PendantUUIDs.batteryService)
            ])
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            guard self.central === central, self.connectedPeripheral === peripheral else { return }
            if (error as? CBError)?.code == .peerRemovedPairingInformation {
                // The pendant forgot this Mac (it was reset) but the Mac still holds the old pairing.
                self.failConnection("The pendant was reset and no longer knows this Mac.")
                self.needsPairingReset = true
                return
            }
            self.failConnection(error.map { "Connection failed: \($0.localizedDescription)" } ?? "Connection failed")
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            guard self.central === central, self.connectedPeripheral === peripheral else { return }
            self.clearConnection()
            self.state = self.enabled ? .disconnected : .disabled
            self.lastEvent = self.enabled
                ? (error.map { "Disconnected: \($0.localizedDescription)" } ?? "Disconnected")
                : "Bluetooth is disabled"
        }
    }
}

extension PendantClient: CBPeripheralDelegate {
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let services = peripheral.services ?? []
        Task { @MainActor in
            guard self.isCurrent(peripheral) else { return }
            if let error {
                self.failConnection("Service discovery failed: \(error.localizedDescription)")
                return
            }
            for service in services {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let characteristics = service.characteristics ?? []
        let serviceUUID = service.uuid.uuidString.uppercased()
        Task { @MainActor in
            guard self.isCurrent(peripheral) else { return }
            if let error {
                self.failConnection("Characteristic discovery failed: \(error.localizedDescription)")
                return
            }
            for characteristic in characteristics {
                switch characteristic.uuid.uuidString.uppercased() {
                case PendantUUIDs.control:
                    self.controlCharacteristic = characteristic
                case PendantUUIDs.data:
                    self.dataCharacteristic = characteristic
                    let source = ObjectIdentifier(characteristic)
                    self.fragments.withLock { $0 = (source, FragmentBuffer()) }
                    peripheral.setNotifyValue(true, for: characteristic)
                case PendantUUIDs.batteryLevel:
                    self.batteryCharacteristic = characteristic
                    peripheral.readValue(for: characteristic)
                    peripheral.setNotifyValue(true, for: characteristic)
                default:
                    break
                }
            }
            if serviceUUID == PendantUUIDs.audioService {
                guard self.controlCharacteristic != nil, self.dataCharacteristic != nil else {
                    self.failConnection("This device does not expose the required pendant characteristics")
                    return
                }
                self.triggerPairingIfPossible()
                self.becomeReadyIfPossible()
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let uuid = characteristic.uuid.uuidString.uppercased()
        let notifying = characteristic.isNotifying
        Task { @MainActor in
            guard self.isCurrent(peripheral), uuid == PendantUUIDs.data else { return }
            if let error {
                self.dataNotificationsReady = false
                self.failConnection("Could not enable pendant notifications: \(error.localizedDescription)")
                return
            }
            self.dataNotificationsReady = notifying
            self.becomeReadyIfPossible()
        }
    }
    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let value = characteristic.value
        let uuid = characteristic.uuid.uuidString.uppercased()
        guard error == nil, let value, uuid == PendantUUIDs.data else {
            Task { @MainActor in
                guard self.isCurrent(peripheral) else { return }
                if let error {
                    self.lastEvent = "Pendant update failed: \(error.localizedDescription)"
                } else if uuid == PendantUUIDs.batteryLevel, let level = value?.first {
                    self.batteryPercent = min(100, Int(level))
                }
            }
            return
        }
        let received = ProcessInfo.processInfo.systemUptime
        let payload: Data
        do {
            let fragment = try PendantWire.decodeEnvelope(value)
            let source = ObjectIdentifier(characteristic)
            guard let complete = try fragments.withLock({ state -> Data? in
                guard state.source == source else { return nil }
                return try state.buffer.receive(fragment)
            }) else { return }
            payload = complete
        } catch {
            Task { @MainActor in
                if self.isCurrent(peripheral) { self.lastEvent = "Ignored malformed pendant data" }
            }
            return
        }
        Task { @MainActor in
            guard self.isCurrent(peripheral), self.dataCharacteristic === characteristic else { return }
            if let status = PendantDeviceStatusParser.decode(from: payload) {
                if self.deviceStatus != status { self.deviceStatus = status }
                self.syncGate.noteStatus(usedPages: status.usedPages)
            }
            do {
                if let ingestor = self.pageIngestor,
                   let ingestion = try await ingestor.ingest(payload, deviceID: peripheral.identifier.uuidString) {
                    guard self.isCurrent(peripheral), self.dataCharacteristic === characteristic else { return }
                    // Only a page counts as the pendant still sending; status messages arrive all the time.
                    self.restartIdleDetection()
                    self.transfer.record(received: received, stored: ProcessInfo.processInfo.systemUptime)
                    if case .stored = ingestion.result { self.storedPageCount += 1 }
                    // protobuf3 leaves a 0 off the wire, so the pendant's very first page has no index field; the ingestor reads it as 0 too.
                    self.ackTracker.recordStored(index: ingestion.storageBuffer.pageIndex ?? 0)
                    self.syncPagesReceived += 1
                    if case .stored = ingestion.result { self.syncPagesNew += 1 }
                    self.publishProgress(payload.count, ingestion.summary == nil
                        ? "Stored raw page; metadata needs review"
                        : "Stored pendant page locally")
                } else {
                    self.publishProgress(payload.count, "Received pendant data")
                }
            } catch PendantPageIngestorError.deviceReportedPageError {
                guard self.isCurrent(peripheral), self.dataCharacteristic === characteristic else { return }
                // The pendant itself says it cannot read this page and sent none of its data, so there is
                // nothing to store. It is not a failure of ours (the ingestor logs it), and it must not stop
                // the pendant from being freed, or a bad block would keep the flash full for ever.
                self.restartIdleDetection()
                self.syncPagesFlagged += 1
                self.publishProgress(payload.count, "Skipped a page the pendant could not read")
            } catch {
                guard self.isCurrent(peripheral), self.dataCharacteristic === characteristic else { return }
                // Several unrelated failures land here (a page the pendant flagged as bad,
                // a missing field, a disk error); say which, and how many, instead of
                // blaming local storage for all of them.
                self.restartIdleDetection()
                self.pageStoreFailureCount += 1
                self.ackTracker.recordFailure()
                self.pageVaultError = "Could not store \(self.pageStoreFailureCount) received pendant page(s). Last error: \(String(describing: error))"
                self.lastEvent = self.pageVaultError ?? "Local page vault error"
            }
            self.onPayload?(payload)
        }
    }

    private func publishProgress(_ bytes: Int, _ message: String) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastProgress >= 0.25 else { return }
        lastProgress = now
        lastPayloadByteCount = bytes
        lastEvent = message
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            guard self.isCurrent(peripheral), characteristic === self.controlCharacteristic else { return }
            self.writeInFlight = false
            if let error {
                self.outboundQueue = []
                // macOS returns insufficientEncryption or insufficientAuthentication
                // on the first bootstrap writes while it silently negotiates bonding;
                // retry until bonding lands instead of treating the OS's own pairing
                // handshake as a failure.
                let bondingHandshakeCodes: Set<CBATTError.Code> = [.insufficientEncryption, .insufficientAuthentication]
                if self.bootstrapSent, !self.bootstrapWriteSucceeded,
                   let attCode = (error as? CBATTError)?.code, bondingHandshakeCodes.contains(attCode),
                   self.bootstrapEncryptionRetryCount < Self.maximumBootstrapEncryptionRetries {
                    self.bootstrapEncryptionRetryCount += 1
                    self.bootstrapSent = false
                    self.lastEvent = "Waiting for pendant pairing to complete"
                    Task { @MainActor in
                        try? await Task.sleep(for: Self.bootstrapRetryDelay)
                        // No-op if the connection moved on (disconnected, replaced) meanwhile.
                        guard self.isCurrent(peripheral) else { return }
                        self.triggerPairingIfPossible()
                    }
                    return
                }
                if let attCode = (error as? CBATTError)?.code, bondingHandshakeCodes.contains(attCode) {
                    self.failConnection("Pairing did not complete (\(error.localizedDescription)). Remove the pendant under System Settings > Bluetooth, then connect again and accept the pairing prompt.")
                    self.needsPairingReset = true
                    return
                }
                self.failConnection("Pendant write failed: \(error.localizedDescription)")
                return
            }
            if self.bootstrapSent, !self.bootstrapWriteSucceeded {
                self.bootstrapWriteSucceeded = true
                self.becomeReadyIfPossible()
            }
            self.writeNextFragmentIfPossible()
        }
    }
}
