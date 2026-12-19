import AudioToolbox
import CoreAudio
import Foundation

public final class AudioDeviceManager: @unchecked Sendable {
    public var onDevicesChanged: (@Sendable () -> Void)?

    private var listenerBlock: AudioObjectPropertyListenerBlock?
    private let queue = DispatchQueue(label: "com.mytranslation.audiodevices", qos: .utility)

    public init() {}

    deinit {
        stopMonitoring()
    }

    public func startMonitoring() {
        guard listenerBlock == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onDevicesChanged?()
        }
        listenerBlock = block
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            block
        )
    }

    public func stopMonitoring() {
        guard let block = listenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            queue,
            block
        )
        listenerBlock = nil
    }

    public func listDevices() -> [AudioDeviceInfo] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize
        ) == noErr, dataSize > 0 else {
            return []
        }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &dataSize,
            &deviceIDs
        ) == noErr else {
            return []
        }

        return deviceIDs.compactMap { buildDeviceInfo($0) }
            .filter { !$0.uid.hasPrefix("com.mytranslation.aggregate.") }
    }

    public func inputDevices() -> [AudioDeviceInfo] {
        listDevices().filter { $0.isInputCapable && !$0.isBlackHole }
    }

    public func outputHeadsetDevices() -> [AudioDeviceInfo] {
        listDevices().filter { $0.isOutputCapable && !$0.isVirtual }
    }

    public func virtualMicDevices() -> [AudioDeviceInfo] {
        listDevices().filter { $0.isVirtual && $0.isOutputCapable && $0.isInputCapable }
    }

    public func findBlackHoleDevice() -> AudioDeviceInfo? {
        listDevices().first { $0.isBlackHole }
    }

    public func isBlackHoleDriverInstalledOnDisk() -> Bool {
        let halPath = "/Library/Audio/Plug-Ins/HAL"
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: halPath) else {
            return false
        }
        return entries.contains { name in
            let lower = name.lowercased()
            return lower == "blackhole2ch.driver"
        }
    }

    public func device(withUID uid: String?) -> AudioDeviceInfo? {
        guard let uid else { return nil }
        return listDevices().first { $0.uid == uid }
    }

    public func defaultInputDevice() -> AudioDeviceInfo? {
        guard let id = readDefaultDevice(selector: kAudioHardwarePropertyDefaultInputDevice) else { return nil }
        return buildDeviceInfo(id)
    }

    public func defaultOutputDevice() -> AudioDeviceInfo? {
        guard let id = readDefaultDevice(selector: kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        return buildDeviceInfo(id)
    }

    public func isDeviceAlive(_ deviceID: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var alive: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &alive) == noErr else {
            return false
        }
        return alive != 0
    }

    public func setPreferredBufferFrameSize(_ frames: UInt32, on deviceID: AudioDeviceID) {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyBufferFrameSize,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value = frames
        let size = UInt32(MemoryLayout<UInt32>.size)
        AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value)
    }

    private func readDefaultDevice(selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        ) == noErr, deviceID != kAudioObjectUnknown else {
            return nil
        }
        return deviceID
    }

    private func buildDeviceInfo(_ deviceID: AudioDeviceID) -> AudioDeviceInfo? {
        guard let name = readCFStringProperty(deviceID, selector: kAudioObjectPropertyName),
              let uid = readCFStringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID) else {
            return nil
        }

        let transport = readUInt32Property(deviceID, selector: kAudioDevicePropertyTransportType) ?? 0
        let sampleRate = readDoubleProperty(deviceID, selector: kAudioDevicePropertyNominalSampleRate) ?? 48_000
        let inputCh = channelCount(deviceID, scope: kAudioDevicePropertyScopeInput)
        let outputCh = channelCount(deviceID, scope: kAudioDevicePropertyScopeOutput)

        let lowerName = name.lowercased()
        let isBlackHole = lowerName.contains("blackhole")
        let isVirtual = transport == kAudioDeviceTransportTypeVirtual ||
            isBlackHole ||
            lowerName.contains("mytranslation")
        let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth ||
            transport == kAudioDeviceTransportTypeBluetoothLE
        let isBuiltInSpeaker = transport == kAudioDeviceTransportTypeBuiltIn &&
            outputCh > 0 &&
            (lowerName.contains("speaker") || lowerName.contains("altavoc") || lowerName.contains("parlante"))

        return AudioDeviceInfo(
            deviceID: deviceID,
            uid: uid,
            name: name,
            transportType: transport,
            inputChannels: inputCh,
            outputChannels: outputCh,
            nominalSampleRate: sampleRate,
            isVirtual: isVirtual,
            isBlackHole: isBlackHole,
            isBluetooth: isBluetooth,
            isBuiltInSpeaker: isBuiltInSpeaker
        )
    }

    private func readCFStringProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &cfStr) == noErr,
              let value = cfStr?.takeRetainedValue() else {
            return nil
        }
        return value as String
    }

    private func readUInt32Property(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private func readDoubleProperty(_ objectID: AudioObjectID, selector: AudioObjectPropertySelector) -> Double? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value) == noErr else {
            return nil
        }
        return value
    }

    private func channelCount(_ objectID: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &dataSize) == noErr, dataSize > 0 else {
            return 0
        }

        let rawPtr = UnsafeMutableRawPointer.allocate(
            byteCount: Int(dataSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawPtr.deallocate() }
        let bufferList = rawPtr.assumingMemoryBound(to: AudioBufferList.self)

        guard AudioObjectGetPropertyData(objectID, &address, 0, nil, &dataSize, bufferList) == noErr else {
            return 0
        }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
