import AppKit
import Carbon.HIToolbox
import Engine

// Register only configured physical keys while the matching emulator is frontmost.
@MainActor final class PlayerShortcuts {
    private static let signature: UInt32 = 0x49534C44
    static let keys = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ1234567890").map(String.init)
    private static let codes = [
        kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F,
        kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K, kVK_ANSI_L,
        kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R,
        kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V, kVK_ANSI_W, kVK_ANSI_X,
        kVK_ANSI_Y, kVK_ANSI_Z, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4,
        kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0
    ]
    private var handler: EventHandlerRef?
    private var handles = [EventHotKeyRef]()
    private var bindings = [UInt32: InputAction]()
    private var nextID: UInt32 = 0
    private var receiver: ((InputAction) -> Void)?

    deinit {
        for handle in handles { UnregisterEventHotKey(handle) }
        if let handler { RemoveEventHandler(handler) }
    }

    func clear() {
        for handle in handles { UnregisterEventHotKey(handle) }
        handles.removeAll()
        bindings.removeAll()
        receiver = nil
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    func register(_ actions: [String: InputAction], receive: @escaping (InputAction) -> Void) -> [String] {
        clear()
        guard !actions.isEmpty else { return [] }
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var hotkey = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &hotkey)
            guard status == noErr, hotkey.signature == 0x49534C44 else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<PlayerShortcuts>.fromOpaque(context).takeUnretainedValue()
            let id = hotkey.id
            MainActor.assumeIsolated {
                if let action = owner.bindings[id] { owner.receiver?(action) }
            }
            return noErr
        }, 1, &event, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return actions.keys.sorted() }
        receiver = receive
        var skipped = [String]()
        for (key, action) in actions {
            guard let index = Self.keys.firstIndex(of: key) else { continue }
            nextID &+= 1
            let id = EventHotKeyID(signature: Self.signature, id: nextID)
            var handle: EventHotKeyRef?
            let result = RegisterEventHotKey(UInt32(Self.codes[index]), UInt32(optionKey), id,
                                             GetApplicationEventTarget(), 0, &handle)
            if result == noErr, let handle {
                handles.append(handle)
                bindings[id.id] = action
            } else { skipped.append(key) }
        }
        return skipped.sorted()
    }
}

extension Model {
    func activateInput(for pid: pid_t) {
        shortcuts.clear()
        inputQueue.cancelAllOperations()
        guard !ending, let app = NSRunningApplication(processIdentifier: pid),
              app.executableURL?.lastPathComponent.hasPrefix("qemu-system-") == true,
              let d = ready.first(where: { !$0.conflict && sdk.hostSample($0, gpu: nil)?.pid == pid }),
              let map = library.keyMaps[d.name], !map.isEmpty else { return }
        let failures = shortcuts.register(map) { [weak self] action in
            guard let self, !self.busy, !self.ending, self.ready.contains(d),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  self.inputQueue.operationCount < 4 else { return }
            let engine = self.sdk
            let operation = BlockOperation()
            operation.addExecutionBlock { [weak self, weak operation] in
                guard let operation, !operation.isCancelled else { return }
                do {
                    try engine.sendInput(action, to: d) {
                        !operation.isCancelled && engine.hostSample(d, gpu: nil)?.pid == pid &&
                        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid && !operation.isCancelled
                    }
                } catch {
                    let note = error.localizedDescription
                    Task { @MainActor [weak self] in
                        guard !operation.isCancelled, self?.ready.contains(d) == true,
                              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                        self?.message = note
                    }
                }
            }
            self.inputQueue.addOperation(operation)
        }
        shortcutConflicts[d.name] = failures.isEmpty ? nil : failures
        if !failures.isEmpty { message = "以下快捷键不可用 · ⌥" + failures.joined(separator: "、⌥") }
    }
}
