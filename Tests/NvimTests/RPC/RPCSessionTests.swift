//
//  Copyright © 2026 Mickaël Menu
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program.  If not, see <http://www.gnu.org/licenses/>.
//

@testable import Nvim
import Foundation
import MessagePack
import Toolkit
import XCTest

final class RPCSessionTests: XCTestCase {
    func testSuccessfulAndErrorResponsesReachMatchingRequests() throws {
        let transport = InMemoryRPCTransport()
        let session = makeSession(transport: transport)
        let responses = Locked<[String: Result<Value, RPCError>]>([:])
        let completed = expectation(description: "Requests completed")
        completed.expectedFulfillmentCount = 2

        let responseError = Value.array([.int(1), .string("Invalid argument")])
        transport.onWrite = { data in
            let request = try decodeRequest(data)
            switch request.method {
            case "success":
                transport.enqueue(response(id: request.id, result: .string("result")))
            case "failure":
                transport.enqueue(response(id: request.id, error: responseError))
            default:
                XCTFail("Unexpected request method: \(request.method)")
            }
        }
        session.start()

        observe(session.request((method: "success", params: []), callbacks: .none)) { result in
            responses.withValue { $0["success"] = result }
            completed.fulfill()
        }
        observe(session.request((method: "failure", params: []), callbacks: .none)) { result in
            responses.withValue { $0["failure"] = result }
            completed.fulfill()
        }

        wait(for: [completed], timeout: 2)

        let values = responses.value
        guard case let .success(value)? = values["success"] else {
            return XCTFail("Expected a successful response")
        }
        XCTAssertEqual(value, .string("result"))

        guard case let .failure(.responseError(error))? = values["failure"] else {
            return XCTFail("Expected an RPC response error")
        }
        XCTAssertEqual(error, responseError)

        closeReceiving(transport, session: session)
    }

    func testUnknownAndDuplicateResponseIDsAreReportedWhileOpen() throws {
        let transport = InMemoryRPCTransport()
        let delegate = RPCSessionDelegateSpy()
        let session = makeSession(transport: transport)
        let requestCompleted = expectation(description: "Request completed")
        let errorsReported = expectation(description: "Unknown IDs reported")
        errorsReported.expectedFulfillmentCount = 2
        delegate.onError = { _ in errorsReported.fulfill() }

        transport.onWrite = { data in
            let request = try decodeRequest(data)
            var messages = response(id: request.id, result: .string("first"))
            messages.append(response(id: request.id, result: .string("duplicate")))
            messages.append(response(id: 999, result: .string("unknown")))
            transport.enqueue(messages)
        }
        session.start(delegate: delegate)

        observe(session.request((method: "request", params: []), callbacks: .none)) { result in
            guard case let .success(value) = result else {
                return XCTFail("Expected the first response to succeed")
            }
            XCTAssertEqual(value, .string("first"))
            requestCompleted.fulfill()
        }

        wait(for: [requestCompleted, errorsReported], timeout: 2)
        XCTAssertEqual(delegate.unknownRequestIDs.sorted(), [0, 999])

        closeReceiving(transport, session: session)
    }

    func testCloseCompletesAllPendingRequestsOnceAndIsIdempotent() {
        let transport = InMemoryRPCTransport()
        let session = makeSession(transport: transport)
        let sent = expectation(description: "Requests sent")
        sent.expectedFulfillmentCount = 3
        transport.onWrite = { _ in sent.fulfill() }

        let completed = expectation(description: "Pending requests completed")
        completed.expectedFulfillmentCount = 3
        let results = Locked<[Result<Value, RPCError>]>([])
        let completionQueue = DispatchQueue(label: "RPCSessionTests.close-completions")
        for index in 0 ..< 3 {
            observe(
                session.request((method: "request-\(index)", params: []), callbacks: .none),
                on: completionQueue
            ) { result in
                results.withValue { $0.append(result) }
                completed.fulfill()
            }
        }

        wait(for: [sent], timeout: 2)
        session.close()
        session.close()
        wait(for: [completed], timeout: 2)
        session.close()
        completionQueue.sync {}

        XCTAssertTrue(session.isClosed)
        XCTAssertEqual(results.value.count, 3)
        results.value.forEach { assertSessionClosed($0) }
    }

    func testRequestAfterCloseDoesNotWriteAndRunsOnSentOnce() {
        let transport = InMemoryRPCTransport()
        let session = makeSession(transport: transport)
        session.close()

        let prepared = expectation(description: "Request prepared")
        let sent = expectation(description: "onSent called")
        let completed = expectation(description: "Request completed")
        let onSentCount = Locked(0)
        let callbacks = RPCRequestCallbacks(
            prepare: {
                prepared.fulfill()
                return .success(())
            },
            onSent: {
                onSentCount.withValue { $0 += 1 }
                sent.fulfill()
            }
        )

        observe(session.request((method: "request", params: []), callbacks: callbacks)) { result in
            assertSessionClosed(result)
            completed.fulfill()
        }

        wait(for: [prepared, sent, completed], timeout: 2)
        XCTAssertEqual(onSentCount.value, 1)
        XCTAssertEqual(transport.writeCount, 0)
    }

    func testClosedRequestReleasesPreparedResource() {
        let transport = InMemoryRPCTransport()
        let session = makeSession(transport: transport)
        let lock = AsyncLock(name: "RPCSessionTests")
        session.close()

        let firstSent = expectation(description: "First resource released")
        let firstCompleted = expectation(description: "First request completed")
        observe(session.request(
            (method: "first", params: []),
            callbacks: RPCRequestCallbacks(
                prepare: lock.acquire,
                onSent: {
                    lock.release()
                    firstSent.fulfill()
                }
            )
        )) { result in
            assertSessionClosed(result)
            firstCompleted.fulfill()
        }
        wait(for: [firstSent, firstCompleted], timeout: 2)

        let secondSent = expectation(description: "Second resource released")
        let secondCompleted = expectation(description: "Second request completed")
        observe(session.request(
            (method: "second", params: []),
            callbacks: RPCRequestCallbacks(
                prepare: lock.acquire,
                onSent: {
                    lock.release()
                    secondSent.fulfill()
                }
            )
        )) { result in
            assertSessionClosed(result)
            secondCompleted.fulfill()
        }
        wait(for: [secondSent, secondCompleted], timeout: 2)

        XCTAssertEqual(transport.writeCount, 0)
    }

    func testEOFClosesSessionAndCompletesPendingRequest() {
        let transport = InMemoryRPCTransport()
        let session = makeSession(transport: transport)
        let sent = expectation(description: "Request sent")
        transport.onWrite = { _ in sent.fulfill() }
        session.start()

        let completed = expectation(description: "Request completed")
        observe(session.request((method: "request", params: []), callbacks: .none)) { result in
            assertSessionClosed(result)
            completed.fulfill()
        }

        wait(for: [sent], timeout: 2)
        transport.finishReceiving()
        wait(for: [completed], timeout: 2)
        XCTAssertTrue(session.isClosed)

        session.close()
    }

    func testWriteFailureCompletesRequestOnceAndRunsOnSent() {
        let transport = InMemoryRPCTransport()
        transport.onWrite = { _ in throw TestIOError.writeFailed }
        let session = makeSession(transport: transport)
        let sent = expectation(description: "onSent called")
        let completed = expectation(description: "Request completed")
        let results = Locked<[Result<Value, RPCError>]>([])
        let onSentCount = Locked(0)

        observe(session.request(
            (method: "request", params: []),
            callbacks: RPCRequestCallbacks(onSent: {
                onSentCount.withValue { $0 += 1 }
                sent.fulfill()
            })
        )) { result in
            results.withValue { $0.append(result) }
            completed.fulfill()
        }

        wait(for: [sent, completed], timeout: 2)
        session.close()
        session.close()

        XCTAssertEqual(transport.writeCount, 1)
        XCTAssertEqual(onSentCount.value, 1)
        XCTAssertEqual(results.value.count, 1)
        assertIOFailure(results.value[0])
    }

    func testServerResponseReportsWriteFailureAndClosedSession() {
        let transport = InMemoryRPCTransport()
        transport.onWrite = { _ in throw TestIOError.writeFailed }
        let session = makeSession(transport: transport)

        assertIOFailure(session.respond(to: 1, with: .success(.string("response"))))
        XCTAssertEqual(transport.writeCount, 1)

        session.close()
        assertSessionClosed(session.respond(to: 2, with: .success(.nil)))
        XCTAssertEqual(transport.writeCount, 1)
    }

    func testCloseRacingWithResponseCompletesRequestOnce() {
        let transport = InMemoryRPCTransport()
        let session = makeSession(transport: transport)
        let sent = expectation(description: "Request sent")
        transport.onWrite = { _ in sent.fulfill() }
        let completed = expectation(description: "Request completed")
        let results = Locked<[Result<Value, RPCError>]>([])
        let completionQueue = DispatchQueue(label: "RPCSessionTests.response-race-completions")
        observe(
            session.request((method: "request", params: []), callbacks: .none),
            on: completionQueue
        ) { result in
            results.withValue { $0.append(result) }
            completed.fulfill()
        }
        wait(for: [sent], timeout: 2)

        let start = DispatchSemaphore(value: 0)
        let racers = DispatchGroup()
        racers.enter()
        DispatchQueue.global().async {
            start.wait()
            session.close()
            racers.leave()
        }
        racers.enter()
        DispatchQueue.global().async {
            start.wait()
            session.endRequest(id: 0, with: .success(.string("response")))
            racers.leave()
        }
        start.signal()
        start.signal()

        XCTAssertEqual(racers.wait(timeout: .now() + 2), .success)
        session.close()
        wait(for: [completed], timeout: 2)
        completionQueue.sync {}

        XCTAssertEqual(results.value.count, 1)
        switch results.value[0] {
        case let .success(value):
            XCTAssertEqual(value, .string("response"))
        case .failure(.sessionClosed):
            break
        default:
            XCTFail("Expected the response or session closure to win")
        }
    }

    func testCloseRacingWithWriteFailureCompletesRequestOnce() {
        let writeStarted = DispatchSemaphore(value: 0)
        let failWrite = DispatchSemaphore(value: 0)
        let transport = InMemoryRPCTransport()
        transport.onWrite = { _ in
            writeStarted.signal()
            failWrite.wait()
            throw TestIOError.writeFailed
        }
        let session = makeSession(transport: transport)
        let completed = expectation(description: "Request completed")
        let onSent = expectation(description: "onSent called")
        let results = Locked<[Result<Value, RPCError>]>([])
        let completionQueue = DispatchQueue(label: "RPCSessionTests.write-race-completions")
        observe(
            session.request(
                (method: "request", params: []),
                callbacks: RPCRequestCallbacks(onSent: { onSent.fulfill() })
            ),
            on: completionQueue
        ) { result in
            results.withValue { $0.append(result) }
            completed.fulfill()
        }

        XCTAssertEqual(writeStarted.wait(timeout: .now() + 2), .success)
        let closeStarted = DispatchSemaphore(value: 0)
        let closeFinished = expectation(description: "Close finished")
        DispatchQueue.global().async {
            closeStarted.signal()
            session.close()
            closeFinished.fulfill()
        }
        XCTAssertEqual(closeStarted.wait(timeout: .now() + 2), .success)
        failWrite.signal()

        wait(for: [onSent, completed, closeFinished], timeout: 2)
        session.close()
        completionQueue.sync {}
        XCTAssertEqual(results.value.count, 1)
        assertIOFailure(results.value[0])
    }

    func testClientRequestAndServerResponseWritesDoNotOverlap() {
        let transport = OverlapDetectingTransport()
        let session = RPCSession(
            logger: nil,
            send: transport.send,
            receive: { Data() }
        )
        addTeardownBlock { session.close() }
        let requestSent = expectation(description: "Client request sent")
        let requestCompleted = expectation(description: "Client request completed")
        observe(session.request(
            (method: "request", params: []),
            callbacks: RPCRequestCallbacks(onSent: { requestSent.fulfill() })
        )) { result in
            assertSessionClosed(result)
            requestCompleted.fulfill()
        }

        XCTAssertEqual(transport.firstWriteStarted.wait(timeout: .now() + 2), .success)
        let responseCompleted = expectation(description: "Server response completed")
        let responseResult = Locked<Result<Void, RPCError>?>(nil)
        DispatchQueue.global().async {
            responseResult.withValue {
                $0 = session.respond(to: 42, with: .success(.string("response")))
            }
            responseCompleted.fulfill()
        }

        wait(for: [requestSent, responseCompleted], timeout: 2)
        session.close()
        wait(for: [requestCompleted], timeout: 2)

        XCTAssertEqual(transport.writeCount, 2)
        XCTAssertEqual(transport.maximumActiveWrites, 1)
        guard case .success? = responseResult.value else {
            return XCTFail("Expected the server response write to succeed")
        }
    }

    func testAPIMapsSessionClosedError() {
        let api = API(
            logger: nil,
            sendRequest: { _ in .failure(.sessionClosed) }
        )
        let completed = expectation(description: "API request completed")

        api.request("nvim_get_mode")
            .getResult(on: .global()) { result in
                guard case .failure(.apiFailed(.rpcSessionClosed)) = result else {
                    return XCTFail("Expected apiFailed(rpcSessionClosed)")
                }
                completed.fulfill()
            }

        wait(for: [completed], timeout: 2)
    }
}

private extension RPCSessionTests {
    func makeSession(transport: InMemoryRPCTransport) -> RPCSession {
        let session = RPCSession(
            logger: nil,
            send: transport.send,
            receive: transport.receive
        )
        addTeardownBlock {
            transport.finishReceiving()
            session.close()
        }
        return session
    }

    func observe(
        _ request: Async<Value, RPCError>,
        on queue: DispatchQueue = .global(),
        completion: @escaping (Result<Value, RPCError>) -> Void
    ) {
        request.getResult(on: queue, completion)
    }

    func closeReceiving(_ transport: InMemoryRPCTransport, session: RPCSession) {
        transport.finishReceiving()
        let closed = expectation(description: "Session closed after EOF")
        DispatchQueue.global().async {
            let timeout = Date().addingTimeInterval(2)
            while !session.isClosed, Date() < timeout {
                Thread.sleep(forTimeInterval: 0.001)
            }
            if session.isClosed {
                closed.fulfill()
            }
        }
        wait(for: [closed], timeout: 2)
        session.close()
    }
}

private final class InMemoryRPCTransport {
    private let receiveCondition = NSCondition()
    private var incoming: [Data] = []
    private var reachedEOF = false

    private let writeLock = NSLock()
    private var writes: [Data] = []
    var onWrite: ((Data) throws -> Void)?

    var writeCount: Int {
        writeLock.whileLocked { writes.count }
    }

    func send(_ data: Data) throws {
        let handler = writeLock.whileLocked { () -> ((Data) throws -> Void)? in
            writes.append(data)
            return onWrite
        }
        try handler?(data)
    }

    func receive() -> Data {
        receiveCondition.whileLocked {
            while incoming.isEmpty, !reachedEOF {
                receiveCondition.wait()
            }
            if incoming.isEmpty {
                return Data()
            }
            return incoming.removeFirst()
        }
    }

    func enqueue(_ data: Data) {
        receiveCondition.whileLocked {
            incoming.append(data)
            receiveCondition.signal()
        }
    }

    func finishReceiving() {
        receiveCondition.whileLocked {
            reachedEOF = true
            receiveCondition.broadcast()
        }
    }
}

private final class OverlapDetectingTransport {
    let firstWriteStarted = DispatchSemaphore(value: 0)

    private let condition = NSCondition()
    private var activeWrites = 0
    private var detectedOverlap = false
    private var _maximumActiveWrites = 0
    private var _writeCount = 0

    var maximumActiveWrites: Int {
        condition.whileLocked { _maximumActiveWrites }
    }

    var writeCount: Int {
        condition.whileLocked { _writeCount }
    }

    func send(_: Data) {
        condition.whileLocked {
            activeWrites += 1
            _writeCount += 1
            _maximumActiveWrites = max(_maximumActiveWrites, activeWrites)
            detectedOverlap = detectedOverlap || activeWrites > 1

            if _writeCount == 1 {
                firstWriteStarted.signal()
                let timeout = Date().addingTimeInterval(0.5)
                while !detectedOverlap, condition.wait(until: timeout) {}
            }

            activeWrites -= 1
            condition.broadcast()
        }
    }
}

private final class RPCSessionDelegateSpy: RPCSessionDelegate {
    private let lock = NSLock()
    private var errors: [RPCError] = []
    var onError: ((RPCError) -> Void)?

    var unknownRequestIDs: [RPCMessageID] {
        lock.whileLocked {
            errors.compactMap {
                guard case let .unknownRequestId(id) = $0 else {
                    return nil
                }
                return id
            }
        }
    }

    func session(
        _: RPCSession,
        didReceiveRequest _: String,
        with _: [Value]
    ) -> Result<Value, Error>? {
        nil
    }

    func session(_: RPCSession, didReceiveNotification _: String, with _: [Value]) {}

    func session(_: RPCSession, didFailWithError error: RPCError) {
        let callback = lock.whileLocked { () -> ((RPCError) -> Void)? in
            errors.append(error)
            return onError
        }
        callback?(error)
    }
}

private final class Locked<Value> {
    private let lock = NSLock()
    private var storedValue: Value

    init(_ value: Value) {
        storedValue = value
    }

    var value: Value {
        lock.whileLocked { storedValue }
    }

    func withValue<T>(_ body: (inout Value) throws -> T) rethrows -> T {
        try lock.whileLocked {
            try body(&storedValue)
        }
    }
}

private enum TestIOError: Error {
    case writeFailed
}

private func response(
    id: RPCMessageID,
    error: Value = .nil,
    result: Value = .nil
) -> Data {
    MessagePack.pack(.array([
        RPCType.response.value,
        .uint(id),
        error.messagePackValue,
        result.messagePackValue,
    ]))
}

private func decodeRequest(_ data: Data) throws -> (id: RPCMessageID, method: String) {
    let value = try Value.from(MessagePack.unpackFirst(data)).get()
    guard
        let body = value.arrayValue,
        body.count == 4,
        body[0].intValue == RPCType.request.rawValue,
        let id = body[1].intValue.map(RPCMessageID.init),
        let method = body[2].stringValue
    else {
        throw TestMessageError.invalidRequest
    }
    return (id, method)
}

private enum TestMessageError: Error {
    case invalidRequest
}

private func assertSessionClosed<Success>(
    _ result: Result<Success, RPCError>,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard case .failure(.sessionClosed) = result else {
        return XCTFail("Expected sessionClosed, got \(result)", file: file, line: line)
    }
}

private func assertIOFailure<Success>(
    _ result: Result<Success, RPCError>,
    file: StaticString = #filePath,
    line: UInt = #line
) {
    guard case .failure(.ioFailure) = result else {
        return XCTFail("Expected ioFailure, got \(result)", file: file, line: line)
    }
}

private extension NSLocking {
    func whileLocked<T>(_ body: () throws -> T) rethrows -> T {
        lock()
        defer { unlock() }
        return try body()
    }
}
