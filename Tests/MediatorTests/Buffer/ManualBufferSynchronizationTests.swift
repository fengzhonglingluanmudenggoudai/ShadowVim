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

final class ManualBufferSynchronizationTests: XCTestCase {
    private let nvimLines = ["let value = 1", "print(value)"]
    private let uiLines = ["let value = 2", "print(value + 1)"]
    private let nvimCursor = BufferPosition(line: 2, column: 4)
    private let nvimVisual = BufferPosition(line: 1, column: 2)
    private let uiSelection = UISelection(
        start: UIPosition(line: 1, column: 5),
        end: UIPosition(line: 1, column: 9)
    )

    func testManualNvimSourceUpdatesUILinesAndModeDerivedSelection() {
        var state = makeState(mode: .visual, lastChanged: .nvim)

        let actions = state.on(.didRequestRefresh(source: .nvim), logger: nil)

        XCTAssertEqual(nonTokenTimeoutActions(in: actions), [
            .uiUpdateLines(nvimLines),
            .uiUpdateSelections([UISelection(
                start: UIPosition(line: 0, column: 1),
                end: UIPosition(line: 1, column: 4)
            )]),
        ])
        XCTAssertEqual(state.token, .synchronizing)
        XCTAssertEqual(state.synchronizationSource, .nvim)

        let timeout = tokenTimeoutID(in: actions)
        XCTAssertEqual(state.on(.didTimeout(id: timeout), logger: nil), [])
        XCTAssertEqual(state.token, .free)
        XCTAssertNil(state.synchronizationSource)
    }

    func testManualUISourceUpdatesNvimLinesAndOneBasedCursor() {
        var state = makeState(lastChanged: .ui)

        let actions = state.on(.didRequestRefresh(source: .ui), logger: nil)

        XCTAssertEqual(nonTokenTimeoutActions(in: actions), [
            .nvimUpdateLines(uiLines),
            .nvimMoveCursor(BufferPosition(line: 2, column: 6)),
        ])
        XCTAssertEqual(state.token, .synchronizing)
        XCTAssertEqual(state.synchronizationSource, .ui)
        _ = tokenTimeoutID(in: actions)
    }

    func testUITargetAcknowledgementsDoNotWriteBackToNvim() {
        var state = makeState(mode: .visual, lastChanged: .nvim)
        let synchronizationActions = state.on(.didRequestRefresh(source: .nvim), logger: nil)
        let expectedSelection = UISelection(
            start: UIPosition(line: 0, column: 1),
            end: UIPosition(line: 1, column: 4)
        )

        XCTAssertEqual(state.on(.uiBufferDidChange(lines: nvimLines), logger: nil), [])
        XCTAssertEqual(state.on(.uiSelectionDidChange(expectedSelection), logger: nil), [])

        XCTAssertEqual(state.ui.lines, nvimLines)
        XCTAssertEqual(state.ui.selection, expectedSelection)
        XCTAssertFalse(state.ui.hasPendingSelection)
        XCTAssertEqual(state.lastChanged, .nvim)
        XCTAssertEqual(state.token, .synchronizing)
        XCTAssertEqual(state.synchronizationSource, .nvim)

        let timeout = tokenTimeoutID(in: synchronizationActions)
        XCTAssertEqual(state.on(.didTimeout(id: timeout), logger: nil), [])
        XCTAssertEqual(state.token, .free)
    }

    func testNvimTargetAcknowledgementsDoNotWriteBackToUI() {
        var state = makeState(lastChanged: .ui)
        let synchronizationActions = state.on(.didRequestRefresh(source: .ui), logger: nil)
        let expectedCursor = BufferPosition(uiSelection.start)

        XCTAssertEqual(state.on(.nvimLinesDidChange(BufLinesEvent(
            changedTick: 1,
            firstLine: 0,
            lastLine: -1,
            lineData: uiLines
        )), logger: nil), [])
        XCTAssertEqual(state.on(.nvimCursorDidChange(NvimCursor(
            buffer: 1,
            cursor: expectedCursor,
            visual: expectedCursor
        )), logger: nil), [])
        XCTAssertEqual(state.on(.nvimModeDidChange(.insert), logger: nil), [])
        XCTAssertEqual(state.on(.nvimDidFlush, logger: nil), [])

        XCTAssertEqual(state.nvim.lines, uiLines)
        XCTAssertEqual(state.nvim.cursorPosition, expectedCursor)
        XCTAssertEqual(state.nvim.mode, .insert)
        XCTAssertEqual(state.input, .ui)
        XCTAssertEqual(state.ui.selection, uiSelection)
        XCTAssertEqual(state.lastChanged, .ui)
        XCTAssertEqual(state.token, .synchronizing)
        XCTAssertEqual(state.synchronizationSource, .ui)

        let timeout = tokenTimeoutID(in: synchronizationActions)
        XCTAssertEqual(state.on(.didTimeout(id: timeout), logger: nil), [])
        XCTAssertEqual(state.token, .free)
    }

    func testStaleIdleTimeoutCannotReverseAcceptedSynchronization() {
        var state = makeState(lastChanged: .ui)
        let idleActions = state.on(.uiBufferDidChange(lines: uiLines), logger: nil)
        let idleTimeout = idleTimeoutID(in: idleActions)
        _ = state.on(.didRequestRefresh(source: .nvim), logger: nil)
        let synchronizingState = state

        XCTAssertEqual(state.on(.didTimeout(id: idleTimeout), logger: nil), [])
        XCTAssertEqual(state, synchronizingState)
        XCTAssertEqual(state.synchronizationSource, .nvim)
    }

    func testRequestsWhileAcquiredOrSynchronizingRingBellWithoutMutation() {
        var acquired = makeState(token: .acquired(owner: .nvim))
        let acquiredBeforeRequest = acquired

        XCTAssertEqual(acquired.on(.didRequestRefresh(source: .ui), logger: nil), [.bell])
        XCTAssertEqual(acquired, acquiredBeforeRequest)

        var synchronizing = makeState()
        _ = synchronizing.on(.didRequestRefresh(source: .nvim), logger: nil)
        let synchronizingBeforeRequest = synchronizing

        XCTAssertEqual(synchronizing.on(.didRequestRefresh(source: .ui), logger: nil), [.bell])
        XCTAssertEqual(synchronizing, synchronizingBeforeRequest)
        XCTAssertEqual(synchronizing.synchronizationSource, .nvim)
    }

    func testAcquiredUITokenTimeoutSynchronizesFromOwnerThenNextTimeoutReleases() {
        var state = CooperativeBufferState(
            nvim: .init(lines: nvimLines),
            ui: .init(lines: nvimLines, selection: uiSelection),
            lastChanged: .nvim
        )

        let acquisitionActions = state.on(.uiBufferDidChange(lines: uiLines), logger: nil)
        XCTAssertEqual(state.token, .acquired(owner: .ui))
        let acquiredTimeout = tokenTimeoutID(in: acquisitionActions)

        let synchronizationActions = state.on(.didTimeout(id: acquiredTimeout), logger: nil)
        XCTAssertEqual(nonTokenTimeoutActions(in: synchronizationActions), [
            .nvimUpdateLines(uiLines),
            .nvimMoveCursor(BufferPosition(line: 2, column: 6)),
        ])
        XCTAssertEqual(state.token, .synchronizing)
        XCTAssertEqual(state.synchronizationSource, .ui)

        let followUpTimeout = tokenTimeoutID(in: synchronizationActions)
        XCTAssertEqual(state.on(.didTimeout(id: followUpTimeout), logger: nil), [])
        XCTAssertEqual(state.token, .free)
        XCTAssertNil(state.synchronizationSource)
    }

    func testAcquiredNvimTokenTimeoutSynchronizesFromOwnerThenNextTimeoutReleases() {
        var state = CooperativeBufferState(
            nvim: .init(lines: nvimLines),
            ui: .init(lines: nvimLines, selection: uiSelection),
            lastChanged: .ui
        )

        XCTAssertEqual(state.on(.nvimLinesDidChange(BufLinesEvent(
            changedTick: 1,
            firstLine: 0,
            lastLine: -1,
            lineData: uiLines
        )), logger: nil), [])
        let acquisitionActions = state.on(.nvimDidFlush, logger: nil)
        XCTAssertEqual(state.token, .acquired(owner: .nvim))
        let acquiredTimeout = tokenTimeoutID(in: acquisitionActions)

        let synchronizationActions = state.on(.didTimeout(id: acquiredTimeout), logger: nil)
        XCTAssertEqual(nonTokenTimeoutActions(in: synchronizationActions), [
            .uiUpdateLines(uiLines),
            .uiUpdateSelections([UISelection(
                start: UIPosition(line: 0, column: 0),
                end: UIPosition(line: 0, column: 1)
            )]),
        ])
        XCTAssertEqual(state.token, .synchronizing)
        XCTAssertEqual(state.synchronizationSource, .nvim)

        let followUpTimeout = tokenTimeoutID(in: synchronizationActions)
        XCTAssertEqual(state.on(.didTimeout(id: followUpTimeout), logger: nil), [])
        XCTAssertEqual(state.token, .free)
        XCTAssertNil(state.synchronizationSource)
    }

    func testEquivalentLinesProduceNoContentOrPositionUpdates() {
        for source in [BufferHost.nvim, .ui] {
            var state = makeState(uiLines: nvimLines)
            XCTAssertEqual(state.on(.didRequestRefresh(source: source), logger: nil), [])
            XCTAssertEqual(state.token, .free)
            XCTAssertNil(state.synchronizationSource)
        }
    }

    func testUITrailingEmptyLineIsEquivalentInBothDirections() {
        for source in [BufferHost.nvim, .ui] {
            var state = makeState(uiLines: nvimLines + [""])
            XCTAssertEqual(state.on(.didRequestRefresh(source: source), logger: nil), [])
            XCTAssertEqual(state.token, .free)
            XCTAssertNil(state.synchronizationSource)
        }
    }

    private func makeState(
        mode: Mode = .normal,
        uiLines: [String]? = nil,
        lastChanged: BufferHost = .ui,
        token: EditionToken = .free,
        synchronizationSource: BufferHost? = nil
    ) -> CooperativeBufferState {
        CooperativeBufferState(
            nvim: .init(
                mode: mode,
                lines: nvimLines,
                cursorPosition: nvimCursor,
                visualPosition: nvimVisual
            ),
            ui: .init(lines: uiLines ?? self.uiLines, selection: uiSelection),
            lastChanged: lastChanged,
            token: token,
            synchronizationSource: synchronizationSource
        )
    }

    private func tokenTimeoutID(
        in actions: [BufferAction],
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> AnyHashable {
        for action in actions {
            if case let .startTimeout(id, duration) = action, duration == 0.2 {
                return id
            }
        }
        XCTFail("Expected a token timeout action in \(actions)", file: file, line: line)
        return "missing-token-timeout"
    }

    private func idleTimeoutID(
        in actions: [BufferAction],
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> AnyHashable {
        for action in actions {
            if case let .startTimeout(id, duration) = action, duration == 1 {
                return id
            }
        }
        XCTFail("Expected an idle timeout action in \(actions)", file: file, line: line)
        return "missing-idle-timeout"
    }

    private func nonTokenTimeoutActions(in actions: [BufferAction]) -> [BufferAction] {
        actions.filter { action in
            if case let .startTimeout(_, duration) = action, duration == 0.2 {
                return false
            }
            return true
        }
    }
}
