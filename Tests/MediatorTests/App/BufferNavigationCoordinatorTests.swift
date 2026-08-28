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

@testable import Mediator
import Nvim
import XCTest

final class BufferNavigationCoordinatorTests: XCTestCase {
    func testBufEnterIsObservedWithModeAndCursorWithoutAnotherEvent() throws {
        XCTAssertTrue(NvimController.modeAndCursorEvents.contains("BufEnter"))

        let decoded = try XCTUnwrap(NvimController.decodeModeAndCursor([
            .int(2),
            .string("n"),
            position(buffer: 2, line: 4, column: 7),
            position(buffer: 2, line: 4, column: 7),
        ]))

        XCTAssertEqual(decoded.0, .normal)
        XCTAssertEqual(decoded.1, NvimCursor(
            buffer: 2,
            cursor: BufferPosition(line: 4, column: 7),
            visual: BufferPosition(line: 4, column: 7)
        ))

        let harness = Harness(handles: [1, 2])
        harness.focus(1)

        // This is a standalone BufEnter snapshot: no separate mode or cursor
        // change is delivered to the navigation policy.
        harness.coordinator.nvimCurrentBufferDidChange(to: decoded.1.buffer)
        harness.coordinator.nvimDidFlush()

        XCTAssertEqual(harness.focusRequests, [2])
    }

    func testNavigationWaitsForFlushAndAppliesSelectionBeforeFocus() {
        let harness = Harness(handles: [1, 2])
        harness.focus(1)

        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        XCTAssertEqual(harness.actions, [])
        XCTAssertEqual(harness.coordinator.pendingBufferHandle, 2)

        harness.coordinator.nvimDidFlush()

        XCTAssertAction(.applySelection(2), precedes: .focus(2), in: harness.actions)
        XCTAssertEqual(harness.coordinator.focusedBufferHandle, 2)
    }

    func testSameBufferAndDuplicateNotificationsDoNotRefocus() {
        let harness = Harness(handles: [1, 2])
        harness.focus(1)

        harness.coordinator.nvimCurrentBufferDidChange(to: 1)
        harness.coordinator.nvimDidFlush()
        XCTAssertEqual(harness.focusRequests, [])

        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimDidFlush()
        XCTAssertEqual(harness.focusRequests, [2])

        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimDidFlush()
        XCTAssertEqual(harness.focusRequests, [2])
    }

    func testRapidSwitchesNavigateOnlyToLatestDestination() {
        let harness = Harness(handles: [1, 2, 3])
        harness.focus(1)

        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimCurrentBufferDidChange(to: 3)
        harness.coordinator.nvimDidFlush()

        XCTAssertEqual(harness.focusRequests, [3])
        XCTAssertEqual(harness.coordinator.focusedBufferHandle, 3)
    }

    func testReturningToFocusedBufferBeforeFlushCancelsNavigation() {
        let harness = Harness(handles: [1, 2])
        harness.focus(1)

        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimCurrentBufferDidChange(to: 1)
        harness.coordinator.nvimDidFlush()

        XCTAssertEqual(harness.focusRequests, [])
        XCTAssertEqual(harness.coordinator.focusedBufferHandle, 1)
    }

    func testXcodeOriginatedFocusDoesNotEchoBackToXcode() {
        let harness = Harness(handles: [1, 2])
        harness.focus(1)

        harness.coordinator.xcodeWillChangeFocus(toKnownBuffer: 2)
        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimDidFlush()
        harness.coordinator.xcodeDidChangeFocus(to: 2)

        XCTAssertEqual(harness.focusRequests, [])
        XCTAssertEqual(harness.coordinator.focusedBufferHandle, 2)
    }

    func testProgrammaticAccessibilityFeedbackIsConsumedWithoutAnotherRequest() {
        let harness = Harness(handles: [1, 2])
        harness.focus(1)
        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimDidFlush()

        XCTAssertTrue(harness.coordinator.consumeProgrammaticXcodeFocus(to: 2))
        XCTAssertFalse(harness.coordinator.consumeProgrammaticXcodeFocus(to: 2))
        harness.coordinator.nvimDidFlush()

        XCTAssertEqual(harness.focusRequests, [2])
        XCTAssertEqual(harness.destination(2).reactivationCount, 0)
        XCTAssertEqual(harness.destination(2).manualSynchronizationCount, 0)
    }

    func testSuccessfulNavigationRoutesSubsequentInputToDestination() {
        let harness = Harness(handles: [1, 2])
        harness.focus(1)
        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimDidFlush()

        harness.sendInput("x")

        XCTAssertEqual(harness.routedBufferHandle, 2)
        XCTAssertEqual(harness.destination(1).receivedInput, [])
        XCTAssertEqual(harness.destination(2).receivedInput, ["x"])
    }

    func testUnknownDestinationBellsAndReactivatesFocusedNvimBufferOnce() {
        let harness = Harness(handles: [1])
        harness.focus(1)

        harness.coordinator.nvimCurrentBufferDidChange(to: 99)
        harness.coordinator.nvimDidFlush()

        XCTAssertEqual(harness.bellCount, 1)
        XCTAssertEqual(harness.destination(1).reactivationCount, 1)
        XCTAssertEqual(harness.coordinator.focusedBufferHandle, 1)
        XCTAssertEqual(harness.focusRequests, [])

        // A duplicate report before Nvim finishes reactivating the source
        // must not repeat the failure recovery.
        harness.coordinator.nvimCurrentBufferDidChange(to: 99)
        harness.coordinator.nvimDidFlush()
        XCTAssertEqual(harness.bellCount, 1)
        XCTAssertEqual(harness.destination(1).reactivationCount, 1)
    }

    func testInvalidOrUnfocusableDestinationUsesFailureRecovery() {
        for availability in [DestinationAvailability.destroyed, .unfocusable] {
            let harness = Harness(handles: [1, 2])
            harness.destination(2).availability = availability
            harness.focus(1)

            harness.coordinator.nvimCurrentBufferDidChange(to: 2)
            harness.coordinator.nvimDidFlush()

            XCTAssertEqual(harness.bellCount, 1)
            XCTAssertEqual(harness.destination(1).reactivationCount, 1)
            XCTAssertEqual(harness.coordinator.focusedBufferHandle, 1)
            XCTAssertEqual(harness.focusRequests, [2], "Focus should be attempted exactly once")
        }
    }

    func testDeactivationUnfocusStopAndTerminationDiscardPendingNavigation() {
        let deactivate = Harness(handles: [1, 2])
        deactivate.focus(1)
        deactivate.coordinator.nvimCurrentBufferDidChange(to: 2)
        deactivate.coordinator.setApplicationActive(false)
        deactivate.coordinator.setApplicationActive(true)
        deactivate.coordinator.nvimDidFlush()
        XCTAssertEqual(deactivate.focusRequests, [])

        let unfocus = Harness(handles: [1, 2])
        unfocus.focus(1)
        unfocus.coordinator.nvimCurrentBufferDidChange(to: 2)
        unfocus.coordinator.xcodeDidUnfocus()
        unfocus.coordinator.nvimDidFlush()
        XCTAssertEqual(unfocus.focusRequests, [])

        for _ in 0 ..< 2 { // AppMediator.stop and application termination.
            let stopped = Harness(handles: [1, 2])
            stopped.focus(1)
            stopped.coordinator.nvimCurrentBufferDidChange(to: 2)
            stopped.coordinator.stop()
            stopped.coordinator.setApplicationActive(true)
            stopped.coordinator.nvimDidFlush()
            XCTAssertEqual(stopped.focusRequests, [])
            XCTAssertNil(stopped.coordinator.focusedBufferHandle)
        }
    }

    func testApplicationLosingFocusBeforeFlushNeverFocusesOrRecovers() {
        let harness = Harness(handles: [1, 2])
        harness.focus(1)
        harness.isApplicationFocused = false

        harness.coordinator.nvimCurrentBufferDidChange(to: 2)
        harness.coordinator.nvimDidFlush()

        XCTAssertEqual(harness.focusRequests, [])
        XCTAssertEqual(harness.bellCount, 0)
        XCTAssertEqual(harness.destination(1).reactivationCount, 0)
        XCTAssertNil(harness.coordinator.pendingBufferHandle)
    }

    func testNavigationHasNoContentOrManualSynchronizationSideEffects() {
        let success = Harness(handles: [1, 2])
        success.focus(1)
        success.coordinator.nvimCurrentBufferDidChange(to: 2)
        success.coordinator.nvimDidFlush()

        let failure = Harness(handles: [1])
        failure.focus(1)
        failure.coordinator.nvimCurrentBufferDidChange(to: 99)
        failure.coordinator.nvimDidFlush()

        for destination in success.allDestinations + failure.allDestinations {
            XCTAssertEqual(destination.contentUpdateCount, 0)
            XCTAssertEqual(destination.manualSynchronizationCount, 0)
        }
    }

    private func position(buffer: Int, line: Int, column: Int) -> Value {
        .array([.int(buffer), .int(line), .int(column), .int(0)])
    }

    private func XCTAssertAction(
        _ first: NavigationAction,
        precedes second: NavigationAction,
        in actions: [NavigationAction],
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard
            let firstIndex = actions.firstIndex(of: first),
            let secondIndex = actions.firstIndex(of: second)
        else {
            XCTFail("Missing actions in \(actions)", file: file, line: line)
            return
        }
        XCTAssertLessThan(firstIndex, secondIndex, file: file, line: line)
    }
}

private enum NavigationAction: Equatable {
    case applySelection(BufferHandle)
    case focus(BufferHandle)
    case reactivate(BufferHandle)
}

private enum DestinationAvailability: Equatable {
    case focusable
    case destroyed
    case unfocusable
}

private final class NavigationDestinationSpy: BufferNavigationDestination {
    let navigationBufferHandle: BufferHandle
    let record: (NavigationAction) -> Void

    var availability: DestinationAvailability = .focusable
    private(set) var reactivationCount = 0
    private(set) var contentUpdateCount = 0
    private(set) var manualSynchronizationCount = 0
    private(set) var receivedInput: [String] = []

    init(handle: BufferHandle, record: @escaping (NavigationAction) -> Void) {
        navigationBufferHandle = handle
        self.record = record
    }

    func applyPendingNvimChanges() {
        // Models BufferMediator applying its mode-derived UI selection during
        // nvimDidFlush. Navigation itself has no content update API.
        record(.applySelection(navigationBufferHandle))
    }

    func focusForNavigation() -> Bool {
        record(.focus(navigationBufferHandle))
        return availability == .focusable
    }

    func reactivateInNvim() {
        reactivationCount += 1
        record(.reactivate(navigationBufferHandle))
    }

    func receiveInput(_ input: String) {
        receivedInput.append(input)
    }
}

private final class Harness {
    private(set) var actions: [NavigationAction] = []
    private(set) var bellCount = 0
    private(set) var routedBufferHandle: BufferHandle?
    var isApplicationFocused = true

    private var destinationByHandle: [BufferHandle: NavigationDestinationSpy] = [:]

    lazy var coordinator = BufferNavigationCoordinator(
        destinations: { [unowned self] in
            allDestinations.map { $0 as any BufferNavigationDestination }
        },
        isApplicationFocused: { [unowned self] in
            isApplicationFocused
        },
        ringBell: { [unowned self] in
            bellCount += 1
        },
        didNavigate: { [unowned self] handle in
            routedBufferHandle = handle
        }
    )

    var allDestinations: [NavigationDestinationSpy] {
        destinationByHandle.values.sorted {
            $0.navigationBufferHandle < $1.navigationBufferHandle
        }
    }

    var focusRequests: [BufferHandle] {
        actions.compactMap { action in
            guard case let .focus(handle) = action else {
                return nil
            }
            return handle
        }
    }

    init(handles: [BufferHandle]) {
        for handle in handles {
            destinationByHandle[handle] = NavigationDestinationSpy(
                handle: handle,
                record: { [weak self] action in
                    self?.actions.append(action)
                }
            )
        }
    }

    func destination(_ handle: BufferHandle) -> NavigationDestinationSpy {
        destinationByHandle[handle]!
    }

    func focus(_ handle: BufferHandle) {
        coordinator.setApplicationActive(true)
        coordinator.xcodeWillChangeFocus(toKnownBuffer: handle)
        coordinator.xcodeDidChangeFocus(to: handle)
        actions = []
    }

    func sendInput(_ input: String) {
        guard let routedBufferHandle = routedBufferHandle else {
            return
        }
        destination(routedBufferHandle).receiveInput(input)
    }
}
