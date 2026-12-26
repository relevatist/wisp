import dnssd
import Foundation

public enum DNSQueryError: Error, Sendable, Equatable {
    case invalidName
    case invalidTimeout
    case serviceError(Int32)
    case timedOut
}

/// Queries SRV and MX records using macOS `dnssd` (`DNSServiceQueryRecord`).
public struct DNSSDRecordQuerier: DNSRecordQuerying, Sendable {
    private static let queue = DispatchQueue(label: "com.relevatist.wisp.dnssd", qos: .userInitiated)

    public init() {}

    public func querySRV(name: String, timeout: TimeInterval) async throws -> [SRVRecord] {
        let records = try await query(name: name, rrtype: UInt16(kDNSServiceType_SRV), timeout: timeout)
        return DNSRecordParser.selectSRV(from: records.compactMap(DNSRecordParser.parseSRV(rdata:)))
    }

    public func queryMX(domain: String, timeout: TimeInterval) async throws -> [MXRecord] {
        let records = try await query(name: domain, rrtype: UInt16(kDNSServiceType_MX), timeout: timeout)
        return DNSRecordParser.selectMX(from: records.compactMap(DNSRecordParser.parseMX(rdata:)))
    }

    private func query(name: String, rrtype: UInt16, timeout: TimeInterval) async throws -> [Data] {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw DNSQueryError.invalidName
        }
        guard timeout > 0 else {
            throw DNSQueryError.invalidTimeout
        }

        let context = DNSSDQueryContext(
            queue: Self.queue,
            name: trimmed,
            rrtype: rrtype,
            timeout: timeout
        )

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                context.start(continuation: continuation)
            }
        } onCancel: {
            context.requestCancel()
        }
    }
}

private let dnsServiceQueryRecordCallback: DNSServiceQueryRecordReply = {
    _, flags, _, errorCode, _, _, _, rdlen, rdata, _, contextPtr in
    guard let contextPtr else { return }
    let context = Unmanaged<DNSSDQueryContext>.fromOpaque(contextPtr).takeUnretainedValue()
    context.handleCallback(flags: flags, errorCode: errorCode, rdlen: rdlen, rdata: rdata)
}

private final class DNSSDQueryContext: @unchecked Sendable {
    private let queue: DispatchQueue
    private let name: String
    private let rrtype: UInt16
    private let timeout: TimeInterval

    private let lock = NSLock()
    private var continuation: CheckedContinuation<[Data], any Error>?
    private var cancelledBeforeStart = false
    private var started = false

    // Queue-confined state.
    private var sdRef: DNSServiceRef?
    private var timer: DispatchSourceTimer?
    private var records: [Data] = []
    private var finished = false

    init(queue: DispatchQueue, name: String, rrtype: UInt16, timeout: TimeInterval) {
        self.queue = queue
        self.name = name
        self.rrtype = rrtype
        self.timeout = timeout
    }

    func start(continuation: CheckedContinuation<[Data], any Error>) {
        let shouldCancelImmediately = lock.withLock { () -> Bool in
            if cancelledBeforeStart {
                return true
            }
            self.continuation = continuation
            started = true
            return false
        }

        if shouldCancelImmediately {
            continuation.resume(throwing: CancellationError())
            return
        }

        queue.async {
            self.startOnQueue()
        }
    }

    func requestCancel() {
        let shouldDispatch = lock.withLock { () -> Bool in
            if !started {
                cancelledBeforeStart = true
                return false
            }
            return true
        }

        if shouldDispatch {
            queue.async {
                self.finishOnQueue(.failure(CancellationError()))
            }
        }
    }

    func handleCallback(
        flags: DNSServiceFlags,
        errorCode: DNSServiceErrorType,
        rdlen: UInt16,
        rdata: UnsafeRawPointer?
    ) {
        guard !finished else { return }

        if errorCode == kDNSServiceErr_NoSuchRecord {
            finishOnQueue(.success([]))
            return
        }
        if errorCode != kDNSServiceErr_NoError {
            finishOnQueue(.failure(DNSQueryError.serviceError(errorCode)))
            return
        }

        if (flags & kDNSServiceFlagsAdd) != 0, let rdata, rdlen > 0 {
            records.append(Data(bytes: rdata, count: Int(rdlen)))
        }

        if (flags & kDNSServiceFlagsMoreComing) == 0 {
            finishOnQueue(.success(records))
        }
    }

    private func startOnQueue() {
        guard !finished else { return }

        let cancelled = lock.withLock { cancelledBeforeStart }
        if cancelled {
            finishOnQueue(.failure(CancellationError()))
            return
        }

        var ref: DNSServiceRef?
        let error = DNSServiceQueryRecord(
            &ref,
            0,
            0,
            name,
            rrtype,
            UInt16(kDNSServiceClass_IN),
            dnsServiceQueryRecordCallback,
            Unmanaged.passUnretained(self).toOpaque()
        )

        guard error == kDNSServiceErr_NoError, let ref else {
            finishOnQueue(.failure(DNSQueryError.serviceError(error)))
            return
        }

        sdRef = ref

        // Keep self retained by the timer until finishOnQueue cancels the timer and deallocates sdRef.
        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(deadline: .now() + timeout)
        source.setEventHandler {
            self.finishOnQueue(.failure(DNSQueryError.timedOut))
        }
        timer = source
        source.resume()

        let dispatchError = DNSServiceSetDispatchQueue(ref, queue)
        if dispatchError != kDNSServiceErr_NoError {
            finishOnQueue(.failure(DNSQueryError.serviceError(dispatchError)))
        }
    }

    private func finishOnQueue(_ result: Result<[Data], any Error>) {
        guard !finished else { return }
        finished = true

        if let ref = sdRef {
            sdRef = nil
            DNSServiceRefDeallocate(ref)
        }

        timer?.cancel()
        timer = nil

        let pending = lock.withLock { () -> CheckedContinuation<[Data], any Error>? in
            let current = continuation
            continuation = nil
            return current
        }
        pending?.resume(with: result)
    }
}
