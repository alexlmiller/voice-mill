import CoreAudio
import Foundation

struct AudioInputDevice: Identifiable, Equatable, Hashable, Sendable {
  var id: AudioDeviceID
  var uid: String
  var name: String
  var isBluetooth: Bool
  var isBuiltIn: Bool
}

/// Observes CoreAudio system-level input device changes (`kAudioHardwarePropertyDefaultInputDevice`
/// and `kAudioHardwarePropertyDevices`) so AirPods / USB mic hot-swaps are detected cleanly.
final class AudioDeviceWatcher: @unchecked Sendable {
  enum ChangeKind: Sendable {
    case defaultInputDeviceChanged
    case deviceListChanged
  }

  private let queue: DispatchQueue
  private let onChange: @Sendable (ChangeKind) -> Void
  private let lock = NSLock()
  private var isObserving = false
  private var defaultInputBlock: AudioObjectPropertyListenerBlock?
  private var deviceListBlock: AudioObjectPropertyListenerBlock?

  init(
    queue: DispatchQueue = DispatchQueue(label: "org.example.voicemill.coreaudio.watcher"),
    onChange: @escaping @Sendable (ChangeKind) -> Void
  ) {
    self.queue = queue
    self.onChange = onChange
  }

  deinit {
    stop()
  }

  func start() {
    lock.lock()
    defer { lock.unlock() }
    guard !isObserving else { return }

    let systemObject = AudioObjectID(kAudioObjectSystemObject)
    let callback = onChange

    var defaultAddress = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let defaultBlock: AudioObjectPropertyListenerBlock = { _, _ in
      callback(.defaultInputDeviceChanged)
    }

    var devicesAddress = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    let devicesBlock: AudioObjectPropertyListenerBlock = { _, _ in
      callback(.deviceListChanged)
    }

    let status1 = AudioObjectAddPropertyListenerBlock(systemObject, &defaultAddress, queue, defaultBlock)
    let status2 = AudioObjectAddPropertyListenerBlock(systemObject, &devicesAddress, queue, devicesBlock)

    if status1 == noErr {
      defaultInputBlock = defaultBlock
    }
    if status2 == noErr {
      deviceListBlock = devicesBlock
    }
    isObserving = (defaultInputBlock != nil || deviceListBlock != nil)
  }

  func stop() {
    lock.lock()
    defer { lock.unlock() }
    guard isObserving else { return }

    let systemObject = AudioObjectID(kAudioObjectSystemObject)
    if let defaultBlock = defaultInputBlock {
      var defaultAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
      AudioObjectRemovePropertyListenerBlock(systemObject, &defaultAddress, queue, defaultBlock)
      defaultInputBlock = nil
    }
    if let devicesBlock = deviceListBlock {
      var devicesAddress = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
      AudioObjectRemovePropertyListenerBlock(systemObject, &devicesAddress, queue, devicesBlock)
      deviceListBlock = nil
    }
    isObserving = false
  }
}

enum AudioDeviceManager {
  static func inputDevices() -> [AudioInputDevice] {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDevices,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
      size > 0
    else { return [] }

    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
    else { return [] }

    return ids.compactMap { deviceID in
      guard hasInputChannels(deviceID), let uid = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID),
        let name = stringProperty(deviceID, selector: kAudioDevicePropertyDeviceNameCFString)
      else { return nil }
      let transport = uint32Property(deviceID, selector: kAudioDevicePropertyTransportType) ?? 0
      let isBluetooth = transport == kAudioDeviceTransportTypeBluetooth
        || transport == kAudioDeviceTransportTypeBluetoothLE
      let isBuiltIn = transport == kAudioDeviceTransportTypeBuiltIn
      return AudioInputDevice(id: deviceID, uid: uid, name: name, isBluetooth: isBluetooth, isBuiltIn: isBuiltIn)
    }
  }

  static func defaultInputDevice() -> AudioInputDevice? {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioHardwarePropertyDefaultInputDevice,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var deviceID: AudioDeviceID = 0
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr
    else { return nil }
    return inputDevices().first { $0.id == deviceID }
  }

  static func deviceID(forUID uid: String) -> AudioDeviceID? {
    inputDevices().first { $0.uid == uid }?.id
  }

  private static func hasInputChannels(_ deviceID: AudioDeviceID) -> Bool {
    var address = AudioObjectPropertyAddress(
      mSelector: kAudioDevicePropertyStreamConfiguration,
      mScope: kAudioDevicePropertyScopeInput,
      mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &size) == noErr, size > 0 else {
      return false
    }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    let listPtr = raw.assumingMemoryBound(to: AudioBufferList.self)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, listPtr) == noErr else {
      return false
    }
    let buffers = UnsafeMutableAudioBufferListPointer(listPtr)
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) } > 0
  }

  private static func stringProperty(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var value: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr,
      let cf = value?.takeUnretainedValue()
    else { return nil }
    return cf as String
  }

  private static func uint32Property(_ deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> UInt32? {
    var address = AudioObjectPropertyAddress(
      mSelector: selector,
      mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain
    )
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value
  }
}
