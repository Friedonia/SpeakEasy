import Carbon.HIToolbox
import Foundation

/// Registers system-wide macOS Carbon hotkeys without requiring Accessibility/Input Monitoring permissions.
@MainActor
final class GlobalHotKeyManager {
    private static let signature: OSType = 0x53504B45 // 'SPKE'
    private static let recordHotKeyID: UInt32 = 1
    private static let copyHotKeyID: UInt32 = 2
    private static weak var activeInstance: GlobalHotKeyManager?

    nonisolated(unsafe) private var eventHandlerRef: EventHandlerRef?
    nonisolated(unsafe) private var recordHotKeyRef: EventHotKeyRef?
    nonisolated(unsafe) private var copyHotKeyRef: EventHotKeyRef?

    private let onToggleRecording: @MainActor () -> Void
    private let onCopyPayload: @MainActor () -> Void

    init(
        onToggleRecording: @escaping @MainActor () -> Void,
        onCopyPayload: @escaping @MainActor () -> Void
    ) {
        self.onToggleRecording = onToggleRecording
        self.onCopyPayload = onCopyPayload
        Self.activeInstance = self
        installHandlerAndRegisterKeys()
    }

    deinit {
        if let recordHotKeyRef { UnregisterEventHotKey(recordHotKeyRef) }
        if let copyHotKeyRef { UnregisterEventHotKey(copyHotKeyRef) }
        if let eventHandlerRef { RemoveEventHandler(eventHandlerRef) }
    }

    private func installHandlerAndRegisterKeys() {
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let paramStatus = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard paramStatus == noErr, hotKeyID.signature == GlobalHotKeyManager.signature else {
                    return OSStatus(eventNotHandledErr)
                }
                let pressedID = hotKeyID.id
                Task { @MainActor in
                    GlobalHotKeyManager.activeInstance?.handleHotKey(id: pressedID)
                }
                return noErr
            },
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )
        guard installStatus == noErr else { return }

        // Option + Command + I -> Toggle Voice Recording
        let recID = EventHotKeyID(signature: Self.signature, id: Self.recordHotKeyID)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_I),
            UInt32(optionKey | cmdKey),
            recID,
            GetApplicationEventTarget(),
            0,
            &recordHotKeyRef
        )

        // Control + Command + C -> Copy current SpeakEasy payload to Clipboard
        let copyID = EventHotKeyID(signature: Self.signature, id: Self.copyHotKeyID)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_C),
            UInt32(controlKey | cmdKey),
            copyID,
            GetApplicationEventTarget(),
            0,
            &copyHotKeyRef
        )
    }

    private func handleHotKey(id: UInt32) {
        switch id {
        case Self.recordHotKeyID:
            onToggleRecording()
        case Self.copyHotKeyID:
            onCopyPayload()
        default:
            break
        }
    }
}
