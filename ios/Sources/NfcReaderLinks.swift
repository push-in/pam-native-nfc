import CoreNFC
import Foundation

/// The part of `NFCNDEFReaderSession` that `NfcModule` drives once a session
/// is running. Tests replace it with a double; the app uses `CoreNfcReaderSession`.
protocol NfcReaderSessionLink: AnyObject {
    /// The object CoreNFC passes to the delegate for this session.
    var backing: AnyObject { get }
    var alertMessage: String { get set }
    func connect(to tag: NfcTagLink, completion: @escaping (Error?) -> Void)
    func invalidate()
}

/// The part of `NFCNDEFTag` that a read or a write uses.
protocol NfcTagLink: AnyObject {
    func queryNDEFStatus(completion: @escaping (NFCNDEFStatus, Int, Error?) -> Void)
    func readNDEF(completion: @escaping (NFCNDEFMessage?, Error?) -> Void)
    func writeNDEF(_ message: NFCNDEFMessage, completion: @escaping (Error?) -> Void)
}

final class CoreNfcReaderSession: NfcReaderSessionLink {
    let session: NFCNDEFReaderSession

    init(_ session: NFCNDEFReaderSession) {
        self.session = session
    }

    var backing: AnyObject { session }

    var alertMessage: String {
        get { session.alertMessage }
        set { session.alertMessage = newValue }
    }

    func connect(to tag: NfcTagLink, completion: @escaping (Error?) -> Void) {
        guard let tag = tag as? CoreNfcTag else {
            completion(NFCReaderError(.readerTransceiveErrorTagConnectionLost))
            return
        }
        session.connect(to: tag.tag) { error in completion(error) }
    }

    func invalidate() {
        session.invalidate()
    }
}

final class CoreNfcTag: NfcTagLink {
    let tag: NFCNDEFTag

    init(_ tag: NFCNDEFTag) {
        self.tag = tag
    }

    func queryNDEFStatus(completion: @escaping (NFCNDEFStatus, Int, Error?) -> Void) {
        tag.queryNDEFStatus { status, capacity, error in completion(status, capacity, error) }
    }

    func readNDEF(completion: @escaping (NFCNDEFMessage?, Error?) -> Void) {
        tag.readNDEF { message, error in completion(message, error) }
    }

    func writeNDEF(_ message: NFCNDEFMessage, completion: @escaping (Error?) -> Void) {
        tag.writeNDEF(message) { error in completion(error) }
    }
}
