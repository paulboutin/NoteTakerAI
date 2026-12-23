import AVFoundation
import Combine
import CoreAudio

struct AudioDevice: Identifiable, Equatable {
    let id: String   // Core Audio UID survives reboots. The numeric ID is only valid while connected.
    let hardwareID: AudioDeviceID
    let name: String
}

enum AudioDirection: String {
    case input = "Microphone"
    case output = "Speakers"
}

struct AudioRoute: Equatable {
    let direction: AudioDirection
    var choices: [AudioDevice]
    var defaultID: String?
    var preference: String
    var savedName: String

    var systemDefault: AudioDevice? { choices.first { $0.id == defaultID } }
    var device: AudioDevice? {
        preference.isEmpty ? systemDefault : choices.first { $0.id == preference }
    }
    var label: String {
        device?.name ?? (preference.isEmpty ? "No device available" : "\(savedName) (disconnected)")
    }
    func resolve() throws -> AudioDevice {
        guard let device else {
            throw AppError.message("\(direction.rawValue) unavailable. Choose another device in NoteTakerAI Settings or reconnect \(preference.isEmpty ? "your device" : savedName).")
        }
        return device
    }
}

@MainActor
final class AudioDevices: ObservableObject {
    @Published private(set) var input: AudioRoute
    @Published private(set) var output: AudioRoute
    private let defaults: UserDefaults
    private var listener: AudioObjectPropertyListenerBlock?
    private let properties = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                              kAudioHardwarePropertyDefaultOutputDevice].map {
        AudioObjectPropertyAddress(mSelector: $0, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func route(_ direction: AudioDirection) -> AudioRoute {
            let key = "audio.\(direction.rawValue)"
            return AudioRoute(direction: direction, choices: [], preference: defaults.string(forKey: key) ?? "",
                              savedName: defaults.string(forKey: key + ".name") ?? direction.rawValue)
        }
        input = route(.input)
        output = route(.output)
        let changed: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor in self?.refresh() }
        }
        listener = changed
        for var property in properties {
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, changed)
        }
        refresh()
    }

    deinit {
        if let listener {
            for var property in properties {
                AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &property, .main, listener)
            }
        }
    }

    func select(_ uid: String, for direction: AudioDirection) {
        var route = direction == .input ? input : output
        guard uid.isEmpty || route.choices.contains(where: { $0.id == uid }) else { return }
        route.preference = uid
        route.savedName = route.device?.name ?? direction.rawValue
        let key = "audio.\(direction.rawValue)"
        defaults.set(uid, forKey: key)
        defaults.set(route.savedName, forKey: key + ".name")
        if direction == .input { input = route } else { output = route }
    }

    func refresh() {
        let system = AudioHardwareSystem.shared
        var mic = input, speakers = output
        mic.defaultID = try? system.defaultInputDevice?.uid
        speakers.defaultID = try? system.defaultOutputDevice?.uid
        mic.choices = []
        speakers.choices = []
        for device in (try? system.devices) ?? [] {
            guard let uid = try? device.uid, let name = try? device.name, !uid.isEmpty,
                  (try? device.isAlive) == true, (try? device.isHidden) != true else { continue }
            let choice = AudioDevice(id: uid, hardwareID: device.id, name: name)
            if (try? device.inputStreamConfiguration.contains { $0.mNumberChannels > 0 }) == true {
                mic.choices.append(choice)
            }
            if (try? device.outputStreamConfiguration.contains { $0.mNumberChannels > 0 }) == true {
                speakers.choices.append(choice)
            }
        }
        if mic != input { input = mic }
        if speakers != output { output = speakers }
    }
}

/// Each session owns a fresh input unit, so a previous selection cannot leak into a new capture.
@MainActor
final class MicrophoneInput {
    private let engine = AVAudioEngine()
    private let device: AudioDevice
    private var observer: NSObjectProtocol?
    private var tapped = false
    let format: AVAudioFormat

    init(device: AudioDevice) throws {
        self.device = device
        let input = engine.inputNode
        let unit = input.auAudioUnit
        if unit.deviceID != device.hardwareID {
            do { try unit.setDeviceID(device.hardwareID) }
            catch { throw AppError.message("Could not select \(device.name). Check the microphone in NoteTakerAI Settings. \(error.localizedDescription)") }
        }
        // The node's output format can still describe the previous device until the tap is installed.
        format = input.inputFormat(forBus: 0)
        guard unit.deviceID == device.hardwareID, format.sampleRate > 0, format.channelCount > 0 else {
            throw AppError.message("\(device.name) is unavailable. Choose another microphone in NoteTakerAI Settings.")
        }
    }

    func start(receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
               interrupted: @escaping @MainActor () -> Void) throws {
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in receive(buffer) }
        tapped = true
        do {
            engine.prepare()
            try engine.start()
            guard engine.inputNode.auAudioUnit.deviceID == device.hardwareID else {
                throw AppError.message("Could not start recording from \(device.name).")
            }
        } catch { stop(); throw error }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.tapped,
                      !self.engine.isRunning || self.engine.inputNode.auAudioUnit.deviceID != self.device.hardwareID else { return }
                interrupted()
            }
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer); self.observer = nil }
        engine.stop()
        if tapped { engine.inputNode.removeTap(onBus: 0); tapped = false }
    }
}
