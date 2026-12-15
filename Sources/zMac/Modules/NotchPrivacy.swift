import CoreMediaIO
import Foundation

// Camera đang bật: kCMIODevicePropertyDeviceIsRunningSomewhere trên từng camera, nghe bằng listener (không poll).
// macOS không cho biết app nào đang dùng camera, chỉ biết có camera đang chạy. Chỉ đọc thuộc tính, không mở camera,
// không cần quyền Camera.

@MainActor
final class CameraWatcher {
    var onChange: ((Bool) -> Void)?
    private var devicesBlock: CMIOObjectPropertyListenerBlock?
    private var deviceBlocks: [(id: CMIOObjectID, block: CMIOObjectPropertyListenerBlock)] = []
    private var lastOn: Bool?

    private static let system = CMIOObjectID(kCMIOObjectSystemObject)

    private static func addr(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    func start() {
        guard devicesBlock == nil else { return }
        var a = Self.addr(kCMIOHardwarePropertyDevices)
        // Cắm / rút camera: nghe lại danh sách.
        let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.watchDevices() } }
        if CMIOObjectAddPropertyListenerBlock(Self.system, &a, .main, block) == noErr { devicesBlock = block }
        watchDevices()
    }

    func stop() {
        if let devicesBlock {
            var a = Self.addr(kCMIOHardwarePropertyDevices)
            CMIOObjectRemovePropertyListenerBlock(Self.system, &a, .main, devicesBlock)
        }
        devicesBlock = nil
        unwatchDevices()
        lastOn = nil
    }

    private func watchDevices() {
        unwatchDevices()
        for id in Self.devices() {
            var a = Self.addr(kCMIODevicePropertyDeviceIsRunningSomewhere)
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in MainActor.assumeIsolated { self?.report() } }
            if CMIOObjectAddPropertyListenerBlock(id, &a, .main, block) == noErr { deviceBlocks.append((id, block)) }
        }
        report()
    }

    private func unwatchDevices() {
        for d in deviceBlocks {
            var a = Self.addr(kCMIODevicePropertyDeviceIsRunningSomewhere)
            CMIOObjectRemovePropertyListenerBlock(d.id, &a, .main, d.block)
        }
        deviceBlocks = []
    }

    private func report() {
        let on = deviceBlocks.contains { Self.isRunning($0.id) }
        guard on != lastOn else { return }
        lastOn = on
        onChange?(on)
    }

    private static func devices() -> [CMIOObjectID] {
        var a = addr(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &a, 0, nil, size, &used, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
    }

    private static func isRunning(_ id: CMIOObjectID) -> Bool {
        var a = addr(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var value: UInt32 = 0
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(id, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr else {
            return false
        }
        return value != 0
    }
}
