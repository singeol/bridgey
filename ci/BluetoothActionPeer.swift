import Foundation

// Use the production payloads and transport with fictional data. No notification
// center, browser, phone or sound APIs are involved in this scenario.
final class BluetoothActionPeer {
    private let linkID = UUID().uuidString.lowercased()
    private let callID = UUID().uuidString.lowercased()
    private var notificationID: String?
    private var enabled = defaultRemoteFeatureState(bluetooth: true)
    private(set) var finished = false

    func receive(_ message: PairingMessage, in session: Session) throws {
        guard BluetoothListener.kinds.contains(message.kind), let key = session.pairingKey,
              let id = message.messageId, session.acceptMessageID(id) else { MacInteropPeer.fail("action envelope") }
        func payload() throws -> Data {
            guard let nonce = message.nonce, let body = message.ciphertext else { MacInteropPeer.fail("action payload") }
            return try decrypt(nonce: nonce, ciphertext: body, key: key)
        }
        func send(_ kind: String, _ data: Data, request: String = UUID().uuidString.lowercased()) throws {
            let box = try encrypt(data, key: key)
            session.send(PairingMessage(kind: kind, sessionId: session.id, messageId: request,
                                        nonce: box.nonce, ciphertext: box.ciphertext))
        }
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        switch message.kind {
        case "features.update":
            let update = try decoder.decode(FeatureStatePayload.self, from: payload())
            guard let flags = update.peerFeatures else { MacInteropPeer.fail("feature map") }
            enabled = flags
            var response = update.features
            response["call_status"] = update.sharesCallStatus
            if session.relay != nil {
                _ = session.updateRelayAccess(update)
                response[RelayConfiguration.extendedFlag] = session.extendedRelay
            }
            try send("features.update", encoder.encode(FeatureStatePayload(
                name: "Mac", version: 1, features: response
            )))
        case "battery.update":
            guard enabled[.battery] == true,
                  let battery = try JSONSerialization.jsonObject(with: payload()) as? [String: Any],
                  battery["level"] as? Int == 67, battery["isCharging"] as? Bool == false
            else { MacInteropPeer.fail("battery") }
            try send("battery.update", JSONSerialization.data(withJSONObject: ["level": 81, "isCharging": true]))
        case "find.start", "find.stopped":
            let alert = try decoder.decode(FindDevicePayload.self, from: payload())
            guard enabled[.findDevice] == true, alert.alertId == "active" else { MacInteropPeer.fail("find") }
            if message.kind == "find.start" {
                try send("find.started", encoder.encode(alert))
                try send("find.stop", encoder.encode(alert))
            }
        case "quick.request", "quick.result":
            guard let action = try JSONSerialization.jsonObject(with: payload()) as? [String: Any],
                  let request = action["requestId"] as? String
            else { MacInteropPeer.fail("quick action") }
            if action["feature"] as? String == "media" {
                guard enabled[.media] == true, message.kind == "quick.request",
                      let sequence = action["sequence"] as? Int, session.quickSequence.accept(feature: "media", sequence: sequence),
                      let command = action["action"] as? String, let value = action["value"] as? String,
                      MediaCommand(command, value: value) == .pause else { MacInteropPeer.fail("media request") }
                try send("quick.result", JSONSerialization.data(withJSONObject: [
                    "version": 1, "feature": "media", "requestId": request, "accepted": true
                ]))
                let state = MediaSnapshot(title: "Test", playing: false).payload(player: .music)
                try send("media.state", JSONSerialization.data(withJSONObject: state))
                return
            }
            guard enabled[.links] == true, action["feature"] as? String == "links"
            else { MacInteropPeer.fail("link envelope") }
            if message.kind == "quick.result" {
                guard request == linkID, action["accepted"] as? Bool == true else { MacInteropPeer.fail("link result") }
                return
            }
            guard let sequence = action["sequence"] as? Int, session.quickSequence.accept(feature: "links", sequence: sequence),
                  action["action"] as? String == "offer", let value = action["value"] as? String,
                  validatedWebLink(value) == "https://example.org/bridgey" else { MacInteropPeer.fail("link") }
            try send("quick.result", JSONSerialization.data(withJSONObject: [
                "version": 1, "feature": "links", "requestId": request, "accepted": true
            ]))
            try send("quick.request", JSONSerialization.data(withJSONObject: [
                "version": 1, "feature": "links", "requestId": linkID, "sequence": 1, "action": "offer", "value": value
            ]))
        case "notifications.post":
            let note = try decoder.decode(RemoteNotificationPayload.self, from: payload())
            guard enabled[.notifications] == true, note.text == String(repeating: "🌉", count: 512),
                  let reply = note.actions?.first, reply.allowsReply else { MacInteropPeer.fail("notification") }
            notificationID = note.notificationId
            try send("notifications.action", encoder.encode(NotificationActionCommandPayload(
                notificationId: note.notificationId, actionToken: reply.actionToken, replyText: "Принято"
            )))
            try send("notifications.dismiss", encoder.encode(NotificationReferencePayload(notificationId: note.notificationId)))
        case "notifications.remove":
            let reference = try decoder.decode(NotificationReferencePayload.self, from: payload())
            guard enabled[.calls] == true, notificationID == reference.notificationId,
                  let number = normalizedPhoneNumber("+1 (202) 555-0142") else { MacInteropPeer.fail("call setup") }
            try send("calls.request", encoder.encode(CallRequestPayload(number: number)), request: callID)
        case "calls.confirmation_required":
            guard id == callID else { MacInteropPeer.fail("call request ID") }
            finished = true
        default: MacInteropPeer.fail("unexpected Bluetooth action")
        }
    }
}
