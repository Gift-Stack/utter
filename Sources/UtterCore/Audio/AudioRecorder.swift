import AVFoundation
import CoreAudio
import Foundation

public struct AudioDevice: Hashable, Sendable, Identifiable {
    public var id: String { uid }
    public var uid: String
    public var name: String
    public var deviceID: AudioDeviceID
    public var isDefault: Bool
    public var isBuiltIn: Bool
}

public enum AudioDevices {
    public static func inputs() -> [AudioDevice] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return [] }
        let defaultID = defaultInput()
        return ids.compactMap { id in
            guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID), let name = string(id, kAudioObjectPropertyName) else { return nil }
            return AudioDevice(uid: uid, name: name, deviceID: id, isDefault: id == defaultID, isBuiltIn: transport(id) == kAudioDeviceTransportTypeBuiltIn)
        }
    }

    public static func defaultInput() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }

    public static func device(uid: String) -> AudioDevice? { inputs().first { $0.uid == uid } }

    static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func transport(_ id: AudioDeviceID) -> UInt32 {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value)
        return value
    }
}

/// Mutes the default output device while dictating and restores it afterwards.
public enum OutputMuter {
    private static var mutedDevice: AudioDeviceID?

    static func defaultOutput() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id)
        return id
    }

    static func setMute(_ device: AudioDeviceID, _ mute: Bool) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectHasProperty(device, &address) else { return false }
        var value: UInt32 = mute ? 1 : 0
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    static func isMuted(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioDevicePropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        return value != 0
    }

    public static func mute() {
        let device = defaultOutput()
        guard mutedDevice == nil, !isMuted(device), setMute(device, true) else { return }
        mutedDevice = device
    }

    public static func restore() {
        guard let device = mutedDevice else { return }
        _ = setMute(device, false)
        mutedDevice = nil
    }
}

/// Captures the microphone with AVAudioEngine, reporting levels for the waveform and
/// handing buffers to the transcriber as they arrive.
public final class AudioRecorder: @unchecked Sendable {
    public var onLevel: ((Float) -> Void)?
    public var onBuffer: ((AVAudioPCMBuffer) -> Void)?
    /// Whisper mode: the waveform reacts to speech about 15 dB softer.
    public var sensitive = false

    /// Plays this file in place of the microphone, in real time and then silence, so the
    /// whole dictation loop can be exercised without anyone speaking.
    nonisolated(unsafe) public static var inputFile: URL?

    private var engine = AVAudioEngine()
    private var feeder: Task<Void, Never>?
    private let lock = NSLock()
    private var startedAt: Date?
    private var peakSinceStart: Float = 0
    public private(set) var isRecording = false

    public init() {}

    public static var permission: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }

    public static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public var inputFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }

    /// Loudest level seen since recording started, 0...1. Used to discard silent presses.
    public var peakLevel: Float {
        lock.lock(); defer { lock.unlock() }
        return peakSinceStart
    }

    public var elapsed: TimeInterval { startedAt.map { Date().timeIntervalSince($0) } ?? 0 }

    public func start(deviceUID: String?) throws {
        if isRecording { return }
        if let file = Self.inputFile {
            try startFeeding(file)
            startedAt = Date()
            isRecording = true
            return
        }
        engine = AVAudioEngine()
        if let uid = deviceUID, let device = AudioDevices.device(uid: uid), let unit = engine.inputNode.audioUnit {
            var id = device.deviceID
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecorderError.noInput }
        lock.lock(); peakSinceStart = 0; lock.unlock()
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.deliver(buffer)
        }
        engine.prepare()
        try engine.start()
        startedAt = Date()
        isRecording = true
    }

    public func stop() {
        guard isRecording else { return }
        if let feeder {
            feeder.cancel()
            self.feeder = nil
        } else {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        isRecording = false
    }

    private func deliver(_ buffer: AVAudioPCMBuffer) {
        let level = Self.level(of: buffer, floor: sensitive ? -65 : -50)
        lock.lock()
        peakSinceStart = max(peakSinceStart, level)
        lock.unlock()
        onLevel?(level)
        onBuffer?(buffer)
    }

    private func startFeeding(_ url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frames: AVAudioFrameCount = 1024
        let tick = Double(frames) / format.sampleRate
        lock.lock(); peakSinceStart = 0; lock.unlock()
        feeder = Task.detached(priority: .userInitiated) { [self] in
            var next = Date()
            while !Task.isCancelled {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
                if (try? file.read(into: buffer, frameCount: frames)) == nil || buffer.frameLength == 0 {
                    buffer.frameLength = frames
                    for channel in 0..<Int(format.channelCount) {
                        buffer.floatChannelData?[channel].update(repeating: 0, count: Int(frames))
                    }
                }
                deliver(buffer)
                next += tick
                let wait = next.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            }
        }
    }

    /// Perceptual level: RMS mapped from `floor` dB...0 dB onto 0...1.
    static func level(of buffer: AVAudioPCMBuffer, floor: Float = -50) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        let samples = data[0]
        for i in 0..<n { sum += samples[i] * samples[i] }
        let rms = sqrt(sum / Float(n))
        let db = 20 * log10(max(rms, 1e-7))
        return max(0, min(1, (db - floor) / -floor))
    }

    public enum RecorderError: Error, LocalizedError {
        case noInput
        public var errorDescription: String? { "No microphone input is available" }
    }
}
