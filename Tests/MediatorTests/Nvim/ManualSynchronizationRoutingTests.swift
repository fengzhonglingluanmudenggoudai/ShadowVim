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
import Toolkit
import XCTest

final class ManualSynchronizationRoutingTests: XCTestCase {
    func testSynchronizationCommandsRegisterAndRouteInTheirDocumentedDirections() throws {
        var handlers: [String: Nvim.RequestHandler] = [:]
        let nvim = NvimContainer(logger: nil).nvim()
        let controller = NvimController(
            nvim: nvim,
            buffers: NvimBuffers(nvim: nvim, logger: nil),
            logger: nil,
            openTUI: {},
            resetShadowVim: {},
            registerUserCommand: { command, _, action in
                handlers[command] = action
                return .success(())
            }
        )
        let delegate = NvimControllerDelegateSpy()
        controller.delegate = delegate

        _ = controller.setupUserCommands()

        let synchronizeUI = try XCTUnwrap(handlers["SVSynchronizeUI"])
        let synchronizeNvim = try XCTUnwrap(handlers["SVSynchronizeNvim"])
        XCTAssertEqual(try synchronizeUI([]), Value.nil)
        XCTAssertEqual(try synchronizeNvim([]), Value.nil)
        XCTAssertEqual(delegate.synchronizationSources, [.nvim, .ui])
    }

    func testFocusedBufferCoordinatorRoutesOnlyToCurrentFocus() {
        let coordinator = FocusedBufferSynchronizationCoordinator()
        let first = BufferSynchronizationSpy()
        let second = BufferSynchronizationSpy()

        coordinator.focus(first)
        coordinator.synchronize(source: .nvim)
        coordinator.focus(second)
        coordinator.synchronize(source: .ui)

        XCTAssertEqual(first.sources, [.nvim])
        XCTAssertEqual(second.sources, [.ui])

        coordinator.unfocus()
        coordinator.synchronize(source: .nvim)
        XCTAssertEqual(first.sources, [.nvim])
        XCTAssertEqual(second.sources, [.ui])
    }

    func testBufferSynchronizationForwarderPreservesDistinctSources() {
        var events: [BufferEvent] = []
        let forwarder = BufferSynchronizationEventForwarder(
            dispatch: { $0() },
            receive: { events.append($0) }
        )

        forwarder.synchronize(source: .nvim)
        forwarder.synchronize(source: .ui)

        XCTAssertEqual(events, [
            .didRequestRefresh(source: .nvim),
            .didRequestRefresh(source: .ui),
        ])
    }
}

private final class BufferSynchronizationSpy: BufferSynchronizationRequesting {
    private(set) var sources: [BufferHost] = []

    func synchronize(source: BufferHost) {
        sources.append(source)
    }
}

private final class NvimControllerDelegateSpy: NvimControllerDelegate {
    private(set) var synchronizationSources: [BufferHost] = []

    func nvimController(_: NvimController, didReceiveUIEvent _: UIEvent) {}

    func nvimController(_: NvimController, didFailWithError _: Error) {}

    func nvimController(_: NvimController, synchronizeFocusedBufferUsing source: BufferHost) {
        synchronizationSources.append(source)
    }

    func nvimController(_: NvimController, setInput _: BufferHost) {}

    func nvimController(_: NvimController, press _: Notation) -> Bool {
        false
    }
}
