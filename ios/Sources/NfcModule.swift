import CoreNFC
import Foundation
import PamNative

public final class NfcModule: NSObject, NativeModule, NFCNDEFReaderSessionDelegate, @unchecked Sendable {
    typealias SessionOpener = (_ module: NfcModule, _ queue: DispatchQueue, _ prompt: String) throws -> NfcReaderSessionLink

    static let unsupportedTagMessage = "Tag does not support NDEF."
    static let unwritableTagMessage = "Tag is read-only or has insufficient capacity."

    // Every field below is read and written on `queue` only. CoreNFC calls the
    // delegate on it, and each tag callback hops back to it.
    private let queue = DispatchQueue(label: "dev.pam.nfc")
    private let openSession: SessionOpener
    private var session: NfcReaderSessionLink?
    private var pending: NFCNDEFMessage?
    private var events: [[String: Any]] = []

    public override convenience init() {
        self.init(openSession: NfcModule.openReaderSession)
    }

    init(openSession: @escaping SessionOpener) {
        self.openSession = openSession
        super.init()
    }

    public func invoke(method: String, payload: Data, completion: @escaping ModuleCompletion) {
        queue.async {
            do {
                let values = try WireMap.decode(payload)
                switch method {
                case "availability":
                    try self.success(["availability": .integer(NFCNDEFReaderSession.readingAvailable ? 1 : 2)], completion)
                case "beginRead":
                    self.pending = nil
                    try self.begin(try values.text("prompt"))
                    try self.success([:], completion)
                case "write":
                    self.pending = try self.message(try values.text("recordsJson"))
                    try self.begin(try values.text("prompt"))
                    try self.success([:], completion)
                case "cancel":
                    self.session?.invalidate()
                    self.session = nil
                    self.pending = nil
                    self.event(3)
                    try self.success([:], completion)
                case "poll":
                    let limit = min(128, max(1, Int(try values.integer("limit"))))
                    let rows = Array(self.events.prefix(limit))
                    self.events.removeFirst(min(limit, self.events.count))
                    let data = try JSONSerialization.data(withJSONObject: rows)
                    try self.success(["json": .text(String(data: data, encoding: .utf8) ?? "[]")], completion)
                default:
                    throw NfcError.invalid
                }
            } catch {
                self.failure(error.localizedDescription, completion)
            }
        }
    }

    // MARK: - NFCNDEFReaderSessionDelegate

    public func readerSession(_ session: NFCNDEFReaderSession, didInvalidateWithError error: Error) {
        queue.async {
            guard let link = self.current(session) else { return }
            self.handleInvalidation(of: link, error: error)
        }
    }

    // CoreNFC never calls this one: implementing readerSession(_:didDetect:)
    // overrides it. The protocol requires it, so it stays empty.
    public func readerSession(_ session: NFCNDEFReaderSession, didDetectNDEFs messages: [NFCNDEFMessage]) {}

    public func readerSession(_ session: NFCNDEFReaderSession, didDetect tags: [NFCNDEFTag]) {
        let tags = tags.map(CoreNfcTag.init)
        queue.async {
            guard let link = self.current(session) else { return }
            self.handle(tags, on: link)
        }
    }

    // MARK: - Session flow

    /// What the delegate does with a session's tags, for a session that is not
    /// an `NFCNDEFReaderSession` (tests).
    func detected(_ tags: [NfcTagLink], on link: NfcReaderSessionLink) {
        queue.async { self.handle(tags, on: link) }
    }

    /// What the delegate does when a session ends, for a session that is not
    /// an `NFCNDEFReaderSession` (tests).
    func invalidated(_ link: NfcReaderSessionLink, error: Error) {
        queue.async { self.handleInvalidation(of: link, error: error) }
    }

    // The methods below run on `queue`.

    private func handle(_ tags: [NfcTagLink], on link: NfcReaderSessionLink) {
        guard isCurrent(link), let tag = tags.first else { return }
        let write = pending
        link.connect(to: tag) { error in
            self.queue.async {
                guard self.isCurrent(link) else { return }
                if let error { return self.fail(link, error.localizedDescription) }
                tag.queryNDEFStatus { status, capacity, error in
                    self.queue.async {
                        guard self.isCurrent(link) else { return }
                        if let error { return self.fail(link, error.localizedDescription) }
                        if let write {
                            self.write(write, to: tag, status: status, capacity: capacity, on: link)
                        } else {
                            self.read(tag, status: status, on: link)
                        }
                    }
                }
            }
        }
    }

    private func handleInvalidation(of link: NfcReaderSessionLink, error: Error) {
        // A session this module ended itself (after a result, on cancel or on a
        // new begin) is no longer current, so its invalidation lands here only
        // when CoreNFC or the user ended it.
        guard isCurrent(link) else { return }
        session = nil
        if (error as? NFCReaderError)?.code != .readerSessionInvalidationErrorUserCanceled {
            event(4, message: error.localizedDescription)
        }
    }

    private func read(_ tag: NfcTagLink, status: NFCNDEFStatus, on link: NfcReaderSessionLink) {
        guard status != .notSupported else { return fail(link, Self.unsupportedTagMessage) }
        tag.readNDEF { message, error in
            self.queue.async {
                guard self.isCurrent(link) else { return }
                // A formatted tag that holds no message reads as an empty record list, as on Android.
                if let error, (error as? NFCReaderError)?.code != .ndefReaderSessionErrorZeroLengthMessage {
                    return self.fail(link, error.localizedDescription)
                }
                self.event(1, records: self.records(message?.records ?? []))
                self.finish(link)
            }
        }
    }

    private func write(_ message: NFCNDEFMessage, to tag: NfcTagLink, status: NFCNDEFStatus, capacity: Int, on link: NfcReaderSessionLink) {
        guard status == .readWrite, message.length <= capacity else { return fail(link, Self.unwritableTagMessage) }
        tag.writeNDEF(message) { error in
            self.queue.async {
                guard self.isCurrent(link) else { return }
                if let error { return self.fail(link, error.localizedDescription) }
                if self.pending === message { self.pending = nil }
                self.event(2)
                link.alertMessage = "NFC tag updated."
                self.finish(link)
            }
        }
    }

    private func fail(_ link: NfcReaderSessionLink, _ message: String) {
        event(4, message: message)
        finish(link)
    }

    /// Ends the session after a result. Clearing `session` first makes the
    /// invalidation callback that follows a no-op.
    private func finish(_ link: NfcReaderSessionLink) {
        session = nil
        link.invalidate()
    }

    private func isCurrent(_ link: NfcReaderSessionLink) -> Bool {
        session === link
    }

    private func current(_ session: NFCNDEFReaderSession) -> NfcReaderSessionLink? {
        guard let link = self.session, link.backing === session else { return nil }
        return link
    }

    private func begin(_ prompt: String) throws {
        let previous = session
        session = nil
        previous?.invalidate()
        session = try openSession(self, queue, prompt)
    }

    /// Reads and writes both go through readerSession(_:didDetect:), which
    /// requires `invalidateAfterFirstRead: false`; `finish` ends the session.
    private static func openReaderSession(_ module: NfcModule, _ queue: DispatchQueue, _ prompt: String) throws -> NfcReaderSessionLink {
        guard NFCNDEFReaderSession.readingAvailable else { throw NfcError.unavailable }
        let session = NFCNDEFReaderSession(delegate: module, queue: queue, invalidateAfterFirstRead: false)
        session.alertMessage = prompt
        session.begin()
        return CoreNfcReaderSession(session)
    }

    // MARK: - Payloads and events

    private func message(_ json: String) throws -> NFCNDEFMessage {
        let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] ?? []
        guard !rows.isEmpty, rows.count <= 128 else { throw NfcError.invalid }
        return NFCNDEFMessage(records: try rows.map { row in
            guard let tnf = NFCTypeNameFormat(rawValue: UInt8(row["tnf"] as? Int ?? -1)),
                  let type = Data(base64Encoded: row["typeBase64"] as? String ?? ""),
                  let id = Data(base64Encoded: row["idBase64"] as? String ?? ""),
                  let payload = Data(base64Encoded: row["payloadBase64"] as? String ?? "")
            else { throw NfcError.invalid }
            return NFCNDEFPayload(format: tnf, type: type, identifier: id, payload: payload)
        })
    }

    private func records(_ rows: [NFCNDEFPayload]) -> String {
        let values = rows.map {
            [
                "tnf": Int($0.typeNameFormat.rawValue),
                "typeBase64": $0.type.base64EncodedString(),
                "idBase64": $0.identifier.base64EncodedString(),
                "payloadBase64": $0.payload.base64EncodedString(),
            ] as [String: Any]
        }
        let data = (try? JSONSerialization.data(withJSONObject: values)) ?? Data("[]".utf8)
        return String(data: data, encoding: .utf8) ?? "[]"
    }

    private func event(_ kind: Int, records: String = "[]", message: String = "") {
        if events.count >= 128 { events.removeFirst() }
        events.append(["kind": kind, "recordsJson": records, "message": String(message.prefix(1024))])
    }

    private func success(_ values: [String: WireValue] = [:], _ completion: ModuleCompletion) throws {
        completion(.success, try WireMap.encode(values))
    }

    private func failure(_ message: String, _ completion: ModuleCompletion) {
        completion(.failure, Data(message.prefix(1024).utf8))
    }
}

private enum NfcError: Error { case unavailable, invalid }

private extension Dictionary where Key == String, Value == WireValue {
    func text(_ key: String) throws -> String {
        guard case let .text(value)? = self[key] else { throw NfcError.invalid }
        return value
    }

    func integer(_ key: String) throws -> Int64 {
        guard case let .integer(value)? = self[key] else { throw NfcError.invalid }
        return value
    }
}
