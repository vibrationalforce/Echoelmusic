import CoreBluetooth
import EchoelCore
import EchoelDSP
import EchoelEngine
import Foundation
import Observation
import os

/// A Bluetooth chest strap (Heart Rate service 0x180D) as a body source: wave W1. Off until the
/// musician turns it on; only then does iOS ask for Bluetooth. This class is the ONE owner of the
/// strap's life — scan, connect, subscribe, stop — as the earlier app learned (a second owner
/// killed a running strap on an unrelated edit).
///
/// The pulse goes through a `BodyChannel`, so it is a value only while it is real: from the strap
/// of the current run, in order, with contact, between 40 and 200 bpm and no older than three
/// seconds. Nothing here invents a pulse; with no strap the value is nil. The breath is read from
/// the strap's beat-to-beat intervals (`BreathEstimator`, W12b), and only while it is clearly a
/// breath; a strap that sends no intervals gives none.
@MainActor
@Observable
final class HeartRateStrap: NSObject {
    typealias Status = StrapConnection
    private(set) var status: Status = .off
    /// The pulse channel: normalized 0 … 1 over 40 … 200 bpm, nil while not measured.
    private(set) var pulse = BodyChannel(maximumAgeMilliseconds: HeartRateStrap.freshMilliseconds)
    /// The last measured rate, only while `pulse` holds a value.
    private(set) var beatsPerMinute: Int?
    /// The sources that carry a value right now — what a route would actually follow. Changes
    /// only when a source starts or stops being measured, so a menu may read it (Law 6).
    private(set) var measuring: Set<ModulationSource> = []

    static let plausibleBeats = 40...200
    /// A strap sends about once a second; three missed packets and the pulse is no longer live.
    static let freshMilliseconds: Int64 = 3_000
    /// Bound the scan and then the whole connect/discover/subscribe sequence separately.
    static let scanSeconds: Double = 20

    private static let service = CBUUID(string: "180D")
    private static let measurement = CBUUID(string: "2A37")

    @ObservationIgnored private var central: CBCentralManager?
    @ObservationIgnored private var peripheral: CBPeripheral?
    @ObservationIgnored private var sequence: Int64 = 0
    @ObservationIgnored private var setupTimeout: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let started = ContinuousClock.now
    /// Where the pulse goes as the heart-rate modulation source (W2). It glides there over about
    /// `glideSeconds` instead of stepping once a second, and is absent the moment the pulse is.
    @ObservationIgnored var output: ModulationInputs?
    @ObservationIgnored private var glide: Task<Void, Never>?
    /// Where each source the strap feeds stands in its glide; absent sources are not in it.
    @ObservationIgnored private var gliding: [ModulationSource: Double] = [:]
    /// BPM packets and RR intervals can stop independently while the BLE connection is still up.
    @ObservationIgnored private var beatHistory = StrapBeatHistory(maximumAgeSeconds: Double(HeartRateStrap.freshMilliseconds) / 1_000)
    /// The sources the strap feeds. The breath joined with its producer (W12b).
    static let feeds: [ModulationSource] = [.heartRate, .hrv, .coherence, .breath]
    static let glideSeconds = 0.6
    static let glideStepSeconds = 1.0 / 30
    @ObservationIgnored private let log = Logger(subsystem: "com.echoelmusic.studio", category: "body")
    /// The strap's life in the diagnostics log (BR-8): on, lost, measured again, off. Fixed words and
    /// durations only, never a pulse: the log is a file the musician shares.
    @ObservationIgnored private var lifecycle = BodySourceLog(.strap)

    var isOn: Bool { status != .off }

    var flowPulse: FlowTempo.LivePulse? {
        isOn ? FlowTempo.LivePulse(from: pulse, at: nowMilliseconds) : nil
    }

    /// The strap owns these values. Another producer's writes to the shared modulation bus
    /// cannot enter its OSC batch. Both deadlines are checked when the connection reads them.
    var connectionReading: BodyEgressReading? {
        let now = nowMilliseconds
        guard isOn, pulse.source == .ble, pulse.freshValue(at: now) != nil,
              let beatsPerMinute else { return nil }
        let intervalsAreFresh = beatHistory.hasFreshIntervals(at: Double(now) / 1_000)
        let hrv = intervalsAreFresh && beatHistory.readings.hrv != nil ? gliding[.hrv] : nil
        let coherence = intervalsAreFresh && beatHistory.readings.coherence != nil ? gliding[.coherence] : nil
        return BodyEgressReading(source: .ble, beatsPerMinute: Double(beatsPerMinute), hrv: hrv, coherence: coherence)
    }

    /// The musician turned the strap on.
    func start() {
        // Choosing the same source after a timeout is an explicit retry. Keep an
        // active subscription and its history intact on incidental repeat taps.
        if status.canRetry { stop() }
        guard !isOn else { return }
        noteLifecycle(lifecycle.start(at: nowMilliseconds))
        apply(.start(.ble, Self.permission(CBCentralManager.authorization)))
        status = .searching
        beatHistory.reset()
        // A new manager separates callbacks from earlier attempts, even for the same strap.
        central = CBCentralManager(delegate: self, queue: nil)
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                self?.apply(.tick)
            }
        }
        glide = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(Self.glideStepSeconds)) } catch { return }
                self?.glideTowardsPulse()
            }
        }
    }

    /// One step of the glide: each source towards its measurement, or absent at once without
    /// one. HRV, coherence and the breath exist only while the pulse does — they come from its beats.
    private func glideTowardsPulse() {
        let factor = 1 - Foundation.exp(-Self.glideStepSeconds / Self.glideSeconds)
        let sampleTime = nowMilliseconds
        let pulseValue = pulse.freshValue(at: sampleTime)
        // The breath is turned to now, and ages while no interval comes.
        beatHistory.age(to: Double(sampleTime) / 1_000)
        for source in Self.feeds {
            let target: Double? = switch source {
            case .heartRate: pulseValue
            case .hrv: pulseValue == nil ? nil : beatHistory.readings.hrv
            case .coherence: pulseValue == nil ? nil : beatHistory.readings.coherence
            case .breath: pulseValue == nil ? nil : beatHistory.breath
            default: nil
            }
            guard let target else {
                if gliding.removeValue(forKey: source) != nil { output?.set(source, nil) }
                continue
            }
            // The breath is already a curve in time, turned to now at every step; a glide would
            // put it behind the breath again.
            let next: Double
            if source == .breath {
                next = target
            } else {
                next = gliding[source].map { $0 + (target - $0) * factor } ?? target
            }
            gliding[source] = next
            output?.set(source, next)
        }
        let now = Set(gliding.keys)
        if now != measuring {
            measuring = now
            noteLifecycle(lifecycle.measures(!now.isEmpty, at: nowMilliseconds))
        }
    }

    /// The musician turned it off: the connection ends and the value is gone.
    func stop() {
        guard isOn else { return }
        noteLifecycle(lifecycle.stop(at: nowMilliseconds))
        setupTimeout?.cancel()
        ticker?.cancel()
        glide?.cancel()
        gliding = [:]
        measuring = []
        beatHistory.reset()
        for source in Self.feeds { output?.set(source, nil) }
        if let central {
            if central.isScanning { central.stopScan() }
            peripheral?.delegate = nil
            if let peripheral { central.cancelPeripheralConnection(peripheral) }
            central.delegate = nil
        }
        central = nil
        peripheral = nil
        apply(.stop)
        status = .off
    }

    // MARK: - Steps

    private var nowMilliseconds: Int64 {
        let elapsed = ContinuousClock.now - started
        return elapsed.components.seconds * 1_000 + elapsed.components.attoseconds / 1_000_000_000_000_000
    }

    @discardableResult
    private func apply(_ event: BodyChannel.Event) -> Bool {
        let step: BodyChannel.Step
        do {
            step = try pulse.step(event, at: nowMilliseconds)
        } catch {
            log.error("body clock went back — \(String(describing: error), privacy: .public)")
            return false
        }
        if step.value == nil {
            if beatsPerMinute != nil { beatHistory.reset() }
            beatsPerMinute = nil
        }
        return step.acceptedSample
    }

    /// Writes a line of the strap's life to the diagnostics log; nil writes nothing.
    private func noteLifecycle(_ line: BodySourceLog.Line?) {
        if let line { DiagnosticLog.app.note(line) }
    }

    private static func permission(_ authorization: CBManagerAuthorization) -> BodyChannel.Permission {
        switch authorization {
        case .allowedAlways: .granted
        case .denied, .restricted: .denied
        case .notDetermined: .unknown
        @unknown default: .unknown
        }
    }

    private func centralChanged(_ central: CBCentralManager) {
        guard isOn else { return }
        let permission = Self.permission(CBCentralManager.authorization)
        apply(.permission(permission, source: .ble, epoch: pulse.epoch))
        if central.state != .poweredOn {
            setupTimeout?.cancel()
            peripheral?.delegate = nil
            peripheral = nil
            clearSignal()
            status = central.state == .unauthorized ? .denied : .unavailable
            return
        }
        guard peripheral == nil else { return }
        scan(central)
    }

    private func clearSignal() {
        noteLifecycle(lifecycle.measures(false, at: nowMilliseconds, losing: .disconnected))
        beatHistory.reset()
        apply(.suspend)
        apply(.resume)
        gliding = [:]
        measuring = []
        for source in Self.feeds { output?.set(source, nil) }
    }

    /// Stop this failed attempt. Re-selecting Heart Rate Strap starts one new bounded scan.
    private func failed(_ device: CBPeripheral) {
        guard device === peripheral else { return }
        setupTimeout?.cancel()
        device.delegate = nil
        peripheral = nil
        if let central, central.state == .poweredOn { central.cancelPeripheralConnection(device) }
        clearSignal()
        status = .lost(device.name ?? "Heart rate strap")
    }

    private func scan(_ central: CBCentralManager) {
        status = .searching
        // A strap already paired by another app is not advertising; ask the system first.
        if let known = central.retrieveConnectedPeripherals(withServices: [Self.service]).first {
            connect(known, with: central)
            return
        }
        central.scanForPeripherals(withServices: [Self.service])
        setupTimeout?.cancel()
        setupTimeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.scanSeconds))
            guard let self, !Task.isCancelled, self.status == .searching else { return }
            self.central?.stopScan()
            self.status = .notFound
        }
    }

    private func connect(_ found: CBPeripheral, with central: CBCentralManager) {
        setupTimeout?.cancel()
        if central.isScanning { central.stopScan() }
        peripheral = found
        found.delegate = self
        status = .connecting(found.name ?? "Heart rate strap")
        // The link, service discovery and notification handshake can each go silent.
        // Cancellation also protects a subsequent attempt with the very same device.
        setupTimeout = Task { @MainActor [weak self, weak found] in
            do { try await Task.sleep(for: .seconds(Self.scanSeconds)) } catch { return }
            guard !Task.isCancelled, let self, let found, self.status.awaitingSubscription,
                  self.peripheral === found else { return }
            self.failed(found)
        }
        central.connect(found)
    }

    private func received(_ bytes: [UInt8]) {
        guard isOn else { return }
        sequence += 1
        let now = nowMilliseconds
        let packet = HeartRateMeasurement(bytes)
        let normalized = packet.flatMap { reading -> Double? in
            guard Self.plausibleBeats.contains(reading.beatsPerMinute) else { return nil }
            return Double(reading.beatsPerMinute - Self.plausibleBeats.lowerBound)
                / Double(Self.plausibleBeats.upperBound - Self.plausibleBeats.lowerBound)
        }
        // Contact reported is full quality; a strap that cannot report contact is trusted less,
        // still above the channel's floor. Off the skin there is no packet, so no value.
        let quality: Double? = packet.map { $0.contact == .detected ? 1 : 0.8 }
        let accepted = apply(.sample(.init(source: .ble, epoch: pulse.epoch, sequence: sequence, capturedMilliseconds: now,
                            value: normalized, quality: quality)))
        if accepted, let packet {
            beatsPerMinute = packet.beatsPerMinute
            beatHistory.receive(packet, at: Double(now) / 1_000)
        }
    }
}

// MARK: - CoreBluetooth (delivered on the main queue: `queue: nil`)

// `@preconcurrency`: CoreBluetooth predates Swift concurrency, and its objects are not Sendable.
// The manager is created with `queue: nil`, so every callback arrives on the main queue; the
// conformance lets these methods stay main-actor isolated, and Swift checks that at entry.
// (`nonisolated` + `MainActor.assumeIsolated` failed the Xcode 26.2 gate: "sending 'central'
// risks causing data races".)
extension HeartRateStrap: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        centralChanged(central)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central, status.acceptsDiscovery, central.state == .poweredOn, self.peripheral == nil else { return }
        connect(peripheral, with: central)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, status.awaitingSubscription, peripheral === self.peripheral else { return }
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, status.awaitingSubscription, peripheral === self.peripheral else { return }
        failed(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard self.central === central, isOn, peripheral === self.peripheral else { return }
        setupTimeout?.cancel()
        peripheral.delegate = nil
        self.peripheral = nil
        clearSignal()
        if central.state == .poweredOn { scan(central) }
        else { status = .unavailable }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard status.awaitingSubscription, peripheral === self.peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            failed(peripheral)
            return
        }
        peripheral.discoverCharacteristics([Self.measurement], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard status.awaitingSubscription, peripheral === self.peripheral else { return }
        guard error == nil, let measurement = service.characteristics?.first(where: { $0.uuid == Self.measurement }) else {
            failed(peripheral)
            return
        }
        peripheral.setNotifyValue(true, for: measurement)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard isOn, peripheral === self.peripheral, characteristic.uuid == Self.measurement else { return }
        guard error == nil, characteristic.isNotifying else {
            failed(peripheral)
            return
        }
        guard status.awaitingSubscription else { return }
        setupTimeout?.cancel()
        status = .connected(peripheral.name ?? "Heart rate strap")
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard status.acceptsMeasurement, peripheral === self.peripheral,
              characteristic.uuid == Self.measurement else { return }
        received(error == nil ? characteristic.value.map { [UInt8]($0) } ?? [] : [])
    }
}
