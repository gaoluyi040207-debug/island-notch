import Carbon
import Foundation

/// Carbon global hot keys (no Accessibility permission required).
/// Panel shortcuts are registered only while the island is expanded so they never steal keys otherwise.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    struct Combo: Hashable { let keyCode: UInt32; let modifiers: UInt32 }

    private var handlers: [UInt32: () -> Void] = [:]
    private var refs: [UInt32: EventHotKeyRef] = [:]
    private var groups: [String: [UInt32]] = [:]
    private var nextId: UInt32 = 1
    private var installed = false

    private func installHandler() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { HotKeyCenter.shared.handlers[id]?() }
            return noErr
        }, 1, &spec, nil, nil)
    }

    func register(group: String, _ combos: [(Combo, () -> Void)]) {
        installHandler()
        unregister(group: group)
        var ids: [UInt32] = []
        for (combo, action) in combos {
            let id = nextId; nextId += 1
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: OSType(0x49534C44), id: id) // 'ISLD'
            if RegisterEventHotKey(combo.keyCode, combo.modifiers, hkID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                refs[id] = ref
                handlers[id] = action
                ids.append(id)
            }
        }
        groups[group] = ids
    }

    func unregister(group: String) {
        for id in groups[group] ?? [] {
            if let r = refs.removeValue(forKey: id) { UnregisterEventHotKey(r) }
            handlers[id] = nil
        }
        groups[group] = nil
    }
}

extension HotKeyCenter.Combo {
    static let cmd = UInt32(cmdKey), ctrl = UInt32(controlKey), opt = UInt32(optionKey), shift = UInt32(shiftKey)
    static func key(_ code: Int, _ mods: UInt32 = 0) -> Self { .init(keyCode: UInt32(code), modifiers: mods) }

    static let digitCodes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
}
