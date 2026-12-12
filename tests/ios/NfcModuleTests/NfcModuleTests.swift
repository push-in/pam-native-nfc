import CoreNFC
import Foundation
import PamNative
import XCTest
@testable import PamNfc

final class NfcModuleTests: XCTestCase {
    private var sessions: [FakeSession] = []
    private var prompts: [String] = []
    private var module: NfcModule!

    override func setUp() {
        super.setUp()
        sessions = []
        prompts = []
        module = NfcModule(openSession: { [unowned self] _, _, prompt in
            let session = FakeSession()
            self.sessions.append(session)
            self.prompts.append(prompt)
            return session
        })
    }

    // MARK: - Reading

    func testReadDeliversTagDiscoveredWithTheRecordsAndNoError() throws {
        try call("beginRead", ["prompt": .text("Hold near a tag.")])
        XCTAssertEqual(prompts, ["Hold near a tag."])
        let tag = FakeTag(status: .readWrite, capacity: 128)
        tag.storedMessage = NFCNDEFMessage(records: [uriRecord("example.com"), textRecord("hi")])

        try detect(tag, on: sessions[0])

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [1])
        XCTAssertEqual(try records(events[0]), [
            Record(tnf: 1, type: "U", id: "", payload: [0x04] + Array("example.com".utf8)),
            Record(tnf: 1, type: "T", id: "", payload: [0x02] + Array("enhi".utf8)),
        ])
        XCTAssertEqual(tag.reads, 1)
        XCTAssertTrue(tag.written.isEmpty)
        XCTAssertEqual(sessions[0].connected.count, 1)
        XCTAssertEqual(sessions[0].invalidations, 1)
    }

    func testTheInvalidationThatFollowsASuccessfulReadAddsNoError() throws {
        try call("beginRead", ["prompt": .text("Read")])
        try detect(FakeTag(status: .readOnly, capacity: 0, message: NFCNDEFMessage(records: [uriRecord("a.example")])), on: sessions[0])

        for code in [NFCReaderError.Code.readerSessionInvalidationErrorUserCanceled, .readerSessionInvalidationErrorFirstNDEFTagRead] {
            module.invalidated(sessions[0], error: NFCReaderError(code))
        }

        XCTAssertEqual(try poll().map(\.kind), [1])
    }

    func testAnEmptyFormattedTagReadsAsNoRecords() throws {
        try call("beginRead", ["prompt": .text("Read")])
        let tag = FakeTag(status: .readWrite, capacity: 128)
        tag.readError = NFCReaderError(.ndefReaderSessionErrorZeroLengthMessage)

        try detect(tag, on: sessions[0])

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [1])
        XCTAssertEqual(events[0].recordsJson, "[]")
    }

    func testATagWithoutNdefIsAnError() throws {
        try call("beginRead", ["prompt": .text("Read")])
        let tag = FakeTag(status: .notSupported, capacity: 0)

        try detect(tag, on: sessions[0])

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [4])
        XCTAssertEqual(events[0].message, NfcModule.unsupportedTagMessage)
        XCTAssertEqual(tag.reads, 0)
        XCTAssertEqual(sessions[0].invalidations, 1)
    }

    func testAReadFailureIsAnError() throws {
        try call("beginRead", ["prompt": .text("Read")])
        let tag = FakeTag(status: .readWrite, capacity: 128)
        tag.readError = NFCReaderError(.readerTransceiveErrorTagConnectionLost)

        try detect(tag, on: sessions[0])

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [4])
        XCTAssertEqual(events[0].message, NFCReaderError(.readerTransceiveErrorTagConnectionLost).localizedDescription)
    }

    func testAConnectionFailureIsAnError() throws {
        try call("beginRead", ["prompt": .text("Read")])
        sessions[0].connectError = NFCReaderError(.readerTransceiveErrorTagNotConnected)
        let tag = FakeTag(status: .readWrite, capacity: 128)

        try detect(tag, on: sessions[0])

        XCTAssertEqual(try poll().map(\.kind), [4])
        XCTAssertEqual(tag.queries, 0)
    }

    // MARK: - Writing

    func testWriteStoresTheMessageAndCompletes() throws {
        try call("write", ["prompt": .text("Write"), "recordsJson": .text(#"[{"tnf":1,"typeBase64":"VQ==","idBase64":"","payloadBase64":"BGV4YW1wbGUuY29t"}]"#)])
        let tag = FakeTag(status: .readWrite, capacity: 128)

        try detect(tag, on: sessions[0])

        XCTAssertEqual(try poll().map(\.kind), [2])
        XCTAssertEqual(tag.written.count, 1)
        XCTAssertEqual(tag.written[0].records.map { Array($0.payload) }, [[0x04] + Array("example.com".utf8)])
        XCTAssertEqual(tag.reads, 0)
        XCTAssertEqual(sessions[0].alertMessage, "NFC tag updated.")
        XCTAssertEqual(sessions[0].invalidations, 1)
    }

    func testWriteToAReadOnlyTagIsAnError() throws {
        try call("write", ["prompt": .text("Write"), "recordsJson": .text(#"[{"tnf":1,"typeBase64":"VQ==","idBase64":"","payloadBase64":"BA=="}]"#)])
        let tag = FakeTag(status: .readOnly, capacity: 128)

        try detect(tag, on: sessions[0])

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [4])
        XCTAssertEqual(events[0].message, NfcModule.unwritableTagMessage)
        XCTAssertTrue(tag.written.isEmpty)
    }

    func testWriteLargerThanTheTagIsAnError() throws {
        try call("write", ["prompt": .text("Write"), "recordsJson": .text(#"[{"tnf":1,"typeBase64":"VQ==","idBase64":"","payloadBase64":"BGV4YW1wbGUuY29t"}]"#)])
        let tag = FakeTag(status: .readWrite, capacity: 4)

        try detect(tag, on: sessions[0])

        XCTAssertEqual(try poll().map(\.kind), [4])
        XCTAssertTrue(tag.written.isEmpty)
    }

    func testAReadAfterAWriteReadsAgain() throws {
        try call("write", ["prompt": .text("Write"), "recordsJson": .text(#"[{"tnf":1,"typeBase64":"VQ==","idBase64":"","payloadBase64":"BA=="}]"#)])
        try detect(FakeTag(status: .readWrite, capacity: 128), on: sessions[0])
        try call("beginRead", ["prompt": .text("Read")])
        let tag = FakeTag(status: .readWrite, capacity: 128, message: NFCNDEFMessage(records: [uriRecord("b.example")]))

        try detect(tag, on: sessions[1])

        XCTAssertEqual(try poll().map(\.kind), [2, 1])
        XCTAssertTrue(tag.written.isEmpty)
    }

    // MARK: - Session lifetime

    func testResultsOfACancelledSessionAreDropped() throws {
        try call("beginRead", ["prompt": .text("Read")])
        let tag = FakeTag(status: .readWrite, capacity: 128, message: NFCNDEFMessage(records: [uriRecord("late.example")]))
        tag.holdRead = true
        module.detected([tag], on: sessions[0])
        wait(for: [tag.readRequested], timeout: 5)

        try call("cancel", [:])
        tag.releaseRead() // its hop to the module queue lands before the poll below

        XCTAssertEqual(sessions[0].invalidations, 1)
        XCTAssertEqual(try poll().map(\.kind), [3])
    }

    func testANewSessionIgnoresTheEndOfTheOneItReplaced() throws {
        try call("beginRead", ["prompt": .text("First")])
        try call("beginRead", ["prompt": .text("Second")])
        XCTAssertEqual(sessions[0].invalidations, 1)

        module.invalidated(sessions[0], error: NFCReaderError(.readerSessionInvalidationErrorSessionTimeout))
        try detect(FakeTag(status: .readWrite, capacity: 128, message: NFCNDEFMessage(records: [uriRecord("c.example")])), on: sessions[1])

        XCTAssertEqual(try poll().map(\.kind), [1])
    }

    func testASessionThatEndsWithoutATagIsAnError() throws {
        try call("beginRead", ["prompt": .text("Read")])

        module.invalidated(sessions[0], error: NFCReaderError(.readerSessionInvalidationErrorSessionTimeout))

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [4])
        XCTAssertEqual(events[0].message, NFCReaderError(.readerSessionInvalidationErrorSessionTimeout).localizedDescription)
    }

    func testTheUserDismissingTheSheetAddsNoError() throws {
        try call("beginRead", ["prompt": .text("Read")])

        module.invalidated(sessions[0], error: NFCReaderError(.readerSessionInvalidationErrorUserCanceled))

        XCTAssertEqual(try poll().map(\.kind), [])
    }

    func testAWriteRequestedWhileAReadIsInFlightNeverWritesTheTagBeingRead() throws {
        try call("beginRead", ["prompt": .text("Read")])
        let tag = FakeTag(status: .readWrite, capacity: 128, message: NFCNDEFMessage(records: [uriRecord("read.example")]))
        tag.holdRead = true
        module.detected([tag], on: sessions[0])
        wait(for: [tag.readRequested], timeout: 5)

        try call("write", ["prompt": .text("Write"), "recordsJson": .text(#"[{"tnf":1,"typeBase64":"VQ==","idBase64":"","payloadBase64":"BA=="}]"#)])
        tag.releaseRead()

        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions[0].invalidations, 1)
        XCTAssertTrue(tag.written.isEmpty)
        XCTAssertEqual(try poll().map(\.kind), [])

        let target = FakeTag(status: .readWrite, capacity: 128)
        try detect(target, on: sessions[1])
        XCTAssertEqual(target.written.count, 1)
        XCTAssertEqual(target.reads, 0)
        XCTAssertEqual(try poll().map(\.kind), [2])
    }

    func testAStatusQueryFailureIsAnErrorForReadsAndWrites() throws {
        let failure = NFCReaderError(.readerTransceiveErrorTagConnectionLost)
        try call("beginRead", ["prompt": .text("Read")])
        let readTag = FakeTag(status: .readWrite, capacity: 128, message: NFCNDEFMessage(records: [uriRecord("q.example")]))
        readTag.queryError = failure
        try detect(readTag, on: sessions[0])

        try call("write", ["prompt": .text("Write"), "recordsJson": .text(#"[{"tnf":1,"typeBase64":"VQ==","idBase64":"","payloadBase64":"BA=="}]"#)])
        let writeTag = FakeTag(status: .readWrite, capacity: 128)
        writeTag.queryError = failure
        try detect(writeTag, on: sessions[1])

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [4, 4])
        XCTAssertEqual(events.map(\.message), [failure.localizedDescription, failure.localizedDescription])
        XCTAssertEqual(readTag.reads, 0)
        XCTAssertTrue(writeTag.written.isEmpty)
    }

    func testAFailedWriteIsAnErrorAndARetryWritesTheSameMessage() throws {
        let json = #"[{"tnf":1,"typeBase64":"VQ==","idBase64":"","payloadBase64":"BGV4YW1wbGUuY29t"}]"#
        try call("write", ["prompt": .text("Write"), "recordsJson": .text(json)])
        let tag = FakeTag(status: .readWrite, capacity: 128)
        tag.writeError = NFCReaderError(.readerTransceiveErrorTagConnectionLost)
        try detect(tag, on: sessions[0])
        module.invalidated(sessions[0], error: NFCReaderError(.readerSessionInvalidationErrorUserCanceled))

        try call("write", ["prompt": .text("Again"), "recordsJson": .text(json)])
        tag.writeError = nil
        try detect(tag, on: sessions[1])

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [4, 2])
        XCTAssertEqual(events[0].message, NFCReaderError(.readerTransceiveErrorTagConnectionLost).localizedDescription)
        XCTAssertEqual(tag.written.count, 1)
    }

    func testADetectionWithoutTagsKeepsTheSessionOpen() throws {
        try call("beginRead", ["prompt": .text("Read")])
        module.detected([], on: sessions[0])
        try detect(FakeTag(status: .readOnly, capacity: 0, message: NFCNDEFMessage(records: [uriRecord("d.example")])), on: sessions[0])

        XCTAssertEqual(try poll().map(\.kind), [1])
        XCTAssertEqual(sessions[0].invalidations, 1)
    }

    func testOnlyTheFirstOfSeveralTagsIsRead() throws {
        try call("beginRead", ["prompt": .text("Read")])
        let first = FakeTag(status: .readWrite, capacity: 128, message: NFCNDEFMessage(records: [uriRecord("first.example")]))
        let second = FakeTag(status: .readWrite, capacity: 128, message: NFCNDEFMessage(records: [uriRecord("second.example")]))
        let ended = sessions[0].expectInvalidation()
        module.detected([first, second], on: sessions[0])
        wait(for: [ended], timeout: 5)

        let events = try poll()
        XCTAssertEqual(events.map(\.kind), [1])
        XCTAssertEqual(try records(events[0]).map(\.payload), [[0x04] + Array("first.example".utf8)])
        XCTAssertEqual(second.reads, 0)
    }

    // MARK: - Helpers

    private func detect(_ tag: FakeTag, on session: FakeSession) throws {
        let ended = session.expectInvalidation()
        module.detected([tag], on: session)
        wait(for: [ended], timeout: 5)
    }

    @discardableResult
    private func call(_ method: String, _ values: [String: WireValue]) throws -> [String: WireValue] {
        let done = expectation(description: method)
        var status: ModuleResultStatus?
        var data = Data()
        module.invoke(method: method, payload: try WireMap.encode(values)) {
            status = $0
            data = $1
            done.fulfill()
        }
        wait(for: [done], timeout: 5)
        guard status == .success else {
            XCTFail("\(method) failed: \(String(decoding: data, as: UTF8.self))")
            return [:]
        }
        return try WireMap.decode(data)
    }

    private func poll() throws -> [Event] {
        guard case let .text(json)? = try call("poll", ["limit": .integer(128)])["json"] else { return [] }
        let rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]] ?? []
        return rows.map { Event(kind: $0["kind"] as? Int ?? 0, recordsJson: $0["recordsJson"] as? String ?? "", message: $0["message"] as? String ?? "") }
    }

    private func records(_ event: Event) throws -> [Record] {
        let rows = try JSONSerialization.jsonObject(with: Data(event.recordsJson.utf8)) as? [[String: Any]] ?? []
        return rows.map {
            Record(
                tnf: $0["tnf"] as? Int ?? -1,
                type: String(decoding: Data(base64Encoded: $0["typeBase64"] as? String ?? "") ?? Data(), as: UTF8.self),
                id: String(decoding: Data(base64Encoded: $0["idBase64"] as? String ?? "") ?? Data(), as: UTF8.self),
                payload: Array(Data(base64Encoded: $0["payloadBase64"] as? String ?? "") ?? Data())
            )
        }
    }

    private func uriRecord(_ host: String) -> NFCNDEFPayload {
        NFCNDEFPayload(format: .nfcWellKnown, type: Data("U".utf8), identifier: Data(), payload: Data([0x04]) + Data(host.utf8))
    }

    private func textRecord(_ text: String) -> NFCNDEFPayload {
        NFCNDEFPayload(format: .nfcWellKnown, type: Data("T".utf8), identifier: Data(), payload: Data([0x02]) + Data("en\(text)".utf8))
    }
}

private struct Event {
    let kind: Int
    let recordsJson: String
    let message: String
}

private struct Record: Equatable {
    let tnf: Int
    let type: String
    let id: String
    let payload: [UInt8]
}

/// Calls back on another queue, as CoreNFC does.
private let callbacks = DispatchQueue(label: "nfc.tests.callbacks", attributes: .concurrent)

private final class FakeSession: NfcReaderSessionLink {
    private let lock = NSLock()
    private var invalidated: XCTestExpectation?
    private(set) var connected: [NfcTagLink] = []
    private(set) var invalidations = 0
    var connectError: Error?
    var alertMessage = ""

    var backing: AnyObject { self }

    func expectInvalidation() -> XCTestExpectation {
        let expectation = XCTestExpectation(description: "session invalidated")
        lock.lock()
        invalidated = expectation
        lock.unlock()
        return expectation
    }

    func connect(to tag: NfcTagLink, completion: @escaping (Error?) -> Void) {
        connected.append(tag)
        let error = connectError
        callbacks.async { completion(error) }
    }

    func invalidate() {
        lock.lock()
        invalidations += 1
        let expectation = invalidated
        invalidated = nil
        lock.unlock()
        expectation?.fulfill()
    }
}

private final class FakeTag: NfcTagLink {
    let status: NFCNDEFStatus
    let capacity: Int
    var storedMessage: NFCNDEFMessage?
    var readError: Error?
    var queryError: Error?
    var writeError: Error?
    var holdRead = false
    let readRequested = XCTestExpectation(description: "read requested")
    private var heldRead: (() -> Void)?
    private(set) var queries = 0
    private(set) var reads = 0
    private(set) var written: [NFCNDEFMessage] = []

    init(status: NFCNDEFStatus, capacity: Int, message: NFCNDEFMessage? = nil) {
        self.status = status
        self.capacity = capacity
        storedMessage = message
    }

    func queryNDEFStatus(completion: @escaping (NFCNDEFStatus, Int, Error?) -> Void) {
        queries += 1
        let status = status, capacity = capacity, error = queryError
        callbacks.async { completion(status, capacity, error) }
    }

    func readNDEF(completion: @escaping (NFCNDEFMessage?, Error?) -> Void) {
        reads += 1
        let message = readError == nil ? storedMessage : nil, error = readError
        if holdRead {
            heldRead = { completion(message, error) }
            readRequested.fulfill()
        } else {
            callbacks.async { completion(message, error) }
        }
    }

    func releaseRead() {
        heldRead?()
        heldRead = nil
    }

    func writeNDEF(_ message: NFCNDEFMessage, completion: @escaping (Error?) -> Void) {
        let error = writeError
        if error == nil { written.append(message) }
        callbacks.async { completion(error) }
    }
}
