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

final class CommandLineMediatorTests: XCTestCase {
    func testComposesFirstCharacterPromptIndentationAndEveryChunk() {
        let (mediator, presenter) = makeActiveMediator()

        mediator.receive(show(
            chunks: [(1, "write "), (2, "file.swift")],
            position: 6,
            firstCharacter: ":",
            prompt: "Save: ",
            indentation: 2
        ))
        mediator.receive(.flush)

        XCTAssertEqual(presenter.actions, [
            .show(CommandLinePresentation(
                blockLines: [],
                command: ":Save:   write file.swift",
                caretUTF16Offset: 15
            )),
        ])
    }

    func testPresentationIsGatedByFlush() {
        let (mediator, presenter) = makeActiveMediator()

        mediator.receive(show(text: "one", position: 0))
        mediator.receive(.cmdlinePosition(position: 3, level: 1))
        XCTAssertEqual(presenter.actions, [])

        mediator.receive(.flush)
        XCTAssertEqual(presenter.actions, [
            .show(CommandLinePresentation(blockLines: [], command: ":one", caretUTF16Offset: 4)),
        ])

        mediator.receive(show(text: "two", position: 1))
        XCTAssertEqual(presenter.actions.count, 1, "A partial redraw frame was presented")

        mediator.receive(.flush)
        XCTAssertEqual(presenter.actions.last, .show(CommandLinePresentation(
            blockLines: [],
            command: ":two",
            caretUTF16Offset: 2
        )))
    }

    func testASCIIByteCaretAtStartMiddleAndEnd() {
        let (mediator, presenter) = makeActiveMediator()
        mediator.receive(show(text: "abcdef", position: 0, firstCharacter: ""))

        for position in [0, 3, 6] {
            mediator.receive(.cmdlinePosition(position: position, level: 1))
            mediator.receive(.flush)
        }

        XCTAssertEqual(presenter.presentations.map(\.caretUTF16Offset), [0, 3, 6])
    }

    func testEmojiByteCaretPlacementAndClamping() {
        let (mediator, presenter) = makeActiveMediator()
        mediator.receive(show(text: "a😀b", position: 0, firstCharacter: ""))

        for position in [-4, 0, 1, 2, 3, 4, 5, 99] {
            mediator.receive(.cmdlinePosition(position: position, level: 1))
            mediator.receive(.flush)
        }

        // The emoji occupies bytes 1..<5 and UTF-16 units 1..<3. Byte
        // positions inside it are normalized to the preceding Character.
        XCTAssertEqual(presenter.presentations.map(\.caretUTF16Offset), [0, 0, 1, 1, 1, 1, 3, 4])
    }

    func testDecomposedTextCaretUsesGraphemeBoundaries() {
        let (mediator, presenter) = makeActiveMediator()
        let decomposed = "e\u{301}x"
        mediator.receive(show(text: decomposed, position: 0, firstCharacter: ""))

        for position in [0, 1, 2, 3, 4] {
            mediator.receive(.cmdlinePosition(position: position, level: 1))
            mediator.receive(.flush)
        }

        // "e + combining acute" is one Character (3 UTF-8 bytes, 2 UTF-16
        // code units), so offsets inside it clamp to its leading boundary.
        XCTAssertEqual(presenter.presentations.map(\.caretUTF16Offset), [0, 0, 0, 2, 3])
    }

    func testNestedLevelsRevealParentBeforeHidingHUD() {
        let (mediator, presenter) = makeActiveMediator()
        mediator.receive(show(text: "parent", position: 6, level: 1))
        mediator.receive(.flush)
        mediator.receive(show(text: "child", position: 5, firstCharacter: "", prompt: "=", level: 2))
        mediator.receive(.flush)
        mediator.receive(.cmdlineHide(level: 2))
        mediator.receive(.flush)
        mediator.receive(.cmdlineHide(level: 1))
        mediator.receive(.flush)

        XCTAssertEqual(presenter.actions, [
            .show(CommandLinePresentation(blockLines: [], command: ":parent", caretUTF16Offset: 7)),
            .show(CommandLinePresentation(blockLines: [], command: "=child", caretUTF16Offset: 6)),
            .show(CommandLinePresentation(blockLines: [], command: ":parent", caretUTF16Offset: 7)),
            .hide,
        ])
    }

    func testExplicitNestedLevelHideKeepsDeeperLevel() {
        let (mediator, presenter) = makeActiveMediator()
        mediator.receive(show(text: "parent", position: 0, level: 1))
        mediator.receive(show(text: "child", position: 0, level: 2))
        mediator.receive(.cmdlineHide(level: 1))
        mediator.receive(.flush)

        XCTAssertEqual(presenter.presentations.map(\.command), [":child"])
    }

    func testSpecialCharacterInsertionOverwriteAndClearing() {
        let (mediator, presenter) = makeActiveMediator()
        mediator.receive(show(text: "abcd", position: 2, firstCharacter: ""))

        mediator.receive(.cmdlineSpecialCharacter(character: "^", shift: true, level: 1))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.last, CommandLinePresentation(
            blockLines: [],
            command: "ab^cd",
            caretUTF16Offset: 2
        ))

        // Position changes move the special character but do not clear it.
        mediator.receive(.cmdlinePosition(position: 4, level: 1))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.last?.command, "abcd^")

        // Neovim specifies that the next show clears the temporary character.
        mediator.receive(show(text: "abcd", position: 2, firstCharacter: ""))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.last?.command, "abcd")

        mediator.receive(.cmdlineSpecialCharacter(character: "~", shift: false, level: 1))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.last, CommandLinePresentation(
            blockLines: [],
            command: "ab~d",
            caretUTF16Offset: 2
        ))

        mediator.receive(show(text: "abcd", position: 4, firstCharacter: ""))
        mediator.receive(.cmdlineSpecialCharacter(character: "~", shift: false, level: 1))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.last?.command, "abcd~")
    }

    func testCommandLineBlockShowAppendAndHide() {
        let (mediator, presenter) = makeActiveMediator()
        mediator.receive(show(text: "", position: 0))
        mediator.receive(.cmdlineBlockShow(lines: [
            text((1, ":function "), (2, "Foo()")),
            text((3, ":  echo \"foo\"")),
        ]))
        mediator.receive(.cmdlineBlockAppend(line: text((4, ":endfunction"))))
        mediator.receive(.flush)

        XCTAssertEqual(presenter.presentations.last?.blockLines, [
            ":function Foo()",
            ":  echo \"foo\"",
            ":endfunction",
        ])

        mediator.receive(.cmdlineBlockHide)
        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.last?.blockLines, [])
    }

    func testInactiveStopAndReactivationClearWithoutLeakingFrames() {
        let presenter = CommandLinePresenterSpy()
        let mediator = CommandLineMediator(presenter: presenter)

        mediator.receive(show(text: "background", position: 10))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.actions, [], "An inactive application presented a command line")

        mediator.setActive(true)
        XCTAssertEqual(presenter.actions, [.hide])
        presenter.actions = []

        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.map(\.command), [":background"])

        mediator.setActive(false)
        XCTAssertEqual(presenter.actions.last, .hide)
        let actionCount = presenter.actions.count
        mediator.receive(show(text: "still-background", position: 0))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.actions.count, actionCount)

        mediator.setActive(true)
        XCTAssertEqual(presenter.actions.last, .hide, "Activation must clear frames accumulated while inactive")
        mediator.stop()
        XCTAssertEqual(presenter.actions.last, .hide)

        presenter.actions = []
        mediator.setActive(true)
        mediator.receive(.flush)
        XCTAssertEqual(presenter.actions, [.hide, .hide], "Stopping must reset all pending command-line state")
    }

    func testApplicationSwitchClearsOldHUDAndOnlyActiveMediatorPresents() {
        let presenter = CommandLinePresenterSpy()
        let first = CommandLineMediator(presenter: presenter)
        let second = CommandLineMediator(presenter: presenter)
        let firstSource = CommandLinePresentationSource(mediator: first)
        let secondSource = CommandLinePresentationSource(mediator: second)
        let coordinator = CommandLinePresentationCoordinator()

        coordinator.activate(firstSource)
        presenter.actions = []
        first.receive(show(text: "first", position: 5))
        first.receive(.flush)
        XCTAssertEqual(presenter.presentations.map(\.command), [":first"])

        coordinator.activate(secondSource)
        XCTAssertEqual(Array(presenter.actions.suffix(2)), [.hide, .hide])

        let actionCount = presenter.actions.count
        first.receive(show(text: "inactive", position: 0))
        first.receive(.flush)
        XCTAssertEqual(presenter.actions.count, actionCount)

        second.receive(show(text: "second", position: 6))
        second.receive(.flush)
        XCTAssertEqual(presenter.presentations.last?.command, ":second")

        second.stop() // Mirrors termination/reset of the active app mediator.
        XCTAssertEqual(presenter.actions.last, .hide)
    }

    func testApplicationDeactivationClearsHUDThroughPresenter() {
        let presenter = CommandLinePresenterSpy()
        let mediator = CommandLineMediator(presenter: presenter)
        let source = CommandLinePresentationSource(mediator: mediator)
        let coordinator = CommandLinePresentationCoordinator()

        coordinator.activate(source)
        presenter.actions = []
        mediator.receive(show(text: "active", position: 6))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.presentations.map(\.command), [":active"])

        coordinator.deactivate(source)
        XCTAssertEqual(presenter.actions.last, .hide)

        let actionCount = presenter.actions.count
        mediator.receive(show(text: "inactive", position: 0))
        mediator.receive(.flush)
        XCTAssertEqual(presenter.actions.count, actionCount)
    }

    private func makeActiveMediator() -> (CommandLineMediator, CommandLinePresenterSpy) {
        let presenter = CommandLinePresenterSpy()
        let mediator = CommandLineMediator(presenter: presenter)
        mediator.setActive(true)
        presenter.actions = []
        return (mediator, presenter)
    }

    private func show(
        text: String,
        position: Int,
        firstCharacter: String = ":",
        prompt: String = "",
        indentation: Int = 0,
        level: Int = 1
    ) -> UIEvent {
        show(
            chunks: [(0, text)],
            position: position,
            firstCharacter: firstCharacter,
            prompt: prompt,
            indentation: indentation,
            level: level
        )
    }

    private func show(
        chunks: [(Int, String)],
        position: Int,
        firstCharacter: String = ":",
        prompt: String = "",
        indentation: Int = 0,
        level: Int = 1
    ) -> UIEvent {
        .cmdlineShow(
            content: UIAttributedText(chunks: chunks.map { .init(attrID: $0.0, text: $0.1) }),
            position: position,
            firstCharacter: firstCharacter,
            prompt: prompt,
            indentation: indentation,
            level: level
        )
    }

    private func text(_ chunks: (Int, String)...) -> UIAttributedText {
        text(chunks)
    }

    private func text(_ chunks: [(Int, String)]) -> UIAttributedText {
        UIAttributedText(chunks: chunks.map { .init(attrID: $0.0, text: $0.1) })
    }
}

private final class CommandLinePresentationSource: CommandLinePresentationActivating {
    let mediator: CommandLineMediator

    init(mediator: CommandLineMediator) {
        self.mediator = mediator
    }

    func setCommandLinePresentationActive(_ active: Bool) {
        mediator.setActive(active)
    }
}

private final class CommandLinePresenterSpy: CommandLinePresenting {
    enum Action: Equatable {
        case show(CommandLinePresentation)
        case hide
    }

    var actions: [Action] = []

    var presentations: [CommandLinePresentation] {
        actions.compactMap {
            guard case let .show(presentation) = $0 else {
                return nil
            }
            return presentation
        }
    }

    func present(commandLine: CommandLinePresentation?) {
        if let commandLine = commandLine {
            actions.append(.show(commandLine))
        } else {
            actions.append(.hide)
        }
    }
}
