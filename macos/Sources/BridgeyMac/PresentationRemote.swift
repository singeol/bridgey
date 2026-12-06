import AppKit
import Carbon

enum KeynoteAction: String, CaseIterable {
    case start, previous, next, stop

    static var runningPlayer: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.iWork.Keynote")
            .first { !$0.isTerminated }
    }

    static func requestPermission(pid: pid_t) -> Bool {
        let target = NSAppleEventDescriptor(processIdentifier: pid)
        return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true) == noErr
    }

    // Keynote's scripting dictionary defines these event classes and IDs.
    func event(target: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let codes: (String, String)
        switch self {
        case .start: codes = ("Knst", "plaY")
        case .previous: codes = ("Kntc", "steB")
        case .next: codes = ("Kntc", "steF")
        case .stop: codes = ("Knst", "stoP")
        }
        func fourCC(_ code: String) -> UInt32 {
            code.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
        }
        let event = NSAppleEventDescriptor(eventClass: fourCC(codes.0), eventID: fourCC(codes.1),
            targetDescriptor: target, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        if self == .start || self == .stop {
            // The start and stop verbs take the front document as their direct parameter.
            let record = NSAppleEventDescriptor.record()
            record.setDescriptor(NSAppleEventDescriptor(typeCode: OSType(cDocument)), forKeyword: AEKeyword(keyAEDesiredClass))
            record.setDescriptor(NSAppleEventDescriptor.null(), forKeyword: AEKeyword(keyAEContainer))
            record.setDescriptor(NSAppleEventDescriptor(enumCode: OSType(formAbsolutePosition)), forKeyword: AEKeyword(keyAEKeyForm))
            record.setDescriptor(NSAppleEventDescriptor(int32: 1), forKeyword: AEKeyword(keyAEKeyData))
            guard let document = record.coerce(toDescriptorType: typeObjectSpecifier) else { return nil }
            event.setParam(document, forKeyword: AEKeyword(keyDirectObject))
        }
        return event
    }

    func dispatch() -> Bool {
        guard let player = Self.runningPlayer,
              let event = event(target: NSAppleEventDescriptor(processIdentifier: player.processIdentifier))
        else { return false }
        let noConsentPrompt = NSAppleEventDescriptor.SendOptions(rawValue: UInt(kAEDoNotPromptForUserConsent))
        return (try? event.sendEvent(options: [.noReply, .neverInteract, noConsentPrompt], timeout: 1)) != nil
    }
}

struct PresentationRemote {
    enum State: Equatable {
        case idle, needsKeynote, needsPermission, checking(UUID), active(UUID)
    }

    private(set) var state: State = .idle
    private var lastDispatch: TimeInterval?

    var grant: String? {
        guard case let .active(id) = state else { return nil }
        return id.uuidString.lowercased()
    }

    mutating func beginAuthorization(playerRunning: Bool) -> UUID? {
        guard grant == nil else { return nil }
        if case .checking = state { return nil }
        guard playerRunning else { state = .needsKeynote; return nil }
        let attempt = UUID()
        state = .checking(attempt)
        return attempt
    }

    mutating func finishAuthorization(_ attempt: UUID, permitted: Bool) {
        guard state == .checking(attempt) else { return }
        state = permitted ? .active(attempt) : .needsPermission
    }

    mutating func command(action: String, grant suppliedGrant: String, now: TimeInterval) -> KeynoteAction? {
        guard let grant, suppliedGrant == grant, let command = KeynoteAction(rawValue: action),
              lastDispatch.map({ now - $0 >= 0.25 }) ?? true else { return nil }
        lastDispatch = now
        return command
    }
}
