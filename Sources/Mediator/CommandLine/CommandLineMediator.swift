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

import Foundation
import Nvim

/// Immutable, display-ready contents for the native command-line HUD.
public struct CommandLinePresentation: Equatable {
    /// Command-line block context displayed above `command`.
    public let blockLines: [String]

    /// Complete command text, including first character, prompt and indent.
    public let command: String

    /// Caret position in `command`, measured in UTF-16 code units for AppKit.
    public let caretUTF16Offset: Int

    public init(blockLines: [String], command: String, caretUTF16Offset: Int) {
        self.blockLines = blockLines
        self.command = command
        self.caretUTF16Offset = caretUTF16Offset
    }
}

/// Receives complete command-line frames for display. Passing `nil` hides any
/// currently presented HUD.
public protocol CommandLinePresenting: AnyObject {
    func present(commandLine: CommandLinePresentation?)
}

/// Reduces external-UI events and presents only complete redraw frames.
///
/// A mediator belongs to one supported application. `setActive(_:)` gates its
/// output so background application Neovim instances can never replace the
/// active application's HUD.
public final class CommandLineMediator {
    private let presenter: CommandLinePresenting
    private var state = CommandLineState()
    private var isActive = false

    public init(presenter: CommandLinePresenting) {
        self.presenter = presenter
    }

    /// Applies a Neovim UI event. State is not presented until `.flush`.
    public func receive(_ event: UIEvent) {
        precondition(Thread.isMainThread)

        if case .flush = event {
            if isActive {
                presenter.present(commandLine: state.presentation)
            }
        } else {
            state.receive(event)
        }
    }

    /// Changes whether the owning supported application is active.
    ///
    /// Activation starts with a clear HUD. This avoids revealing a stale frame
    /// accumulated while the application was inactive; its next flush will
    /// present a current, complete frame.
    public func setActive(_ active: Bool) {
        precondition(Thread.isMainThread)
        guard active != isActive else {
            return
        }

        isActive = active
        presenter.present(commandLine: nil)
    }

    /// Clears pending and visible state when the owning mediator stops.
    public func stop() {
        precondition(Thread.isMainThread)

        state = CommandLineState()
        if isActive {
            presenter.present(commandLine: nil)
        }
        isActive = false
    }
}

private struct CommandLineState {
    private struct SpecialCharacter {
        let character: String
        let shift: Bool
    }

    private struct Level {
        let content: UIAttributedText
        var position: Int
        let firstCharacter: String
        let prompt: String
        let indentation: Int
        var specialCharacter: SpecialCharacter?
    }

    private var levels: [Int: Level] = [:]
    private var blockLines: [UIAttributedText] = []

    var presentation: CommandLinePresentation? {
        guard
            let activeLevel = levels.keys.max(),
            let level = levels[activeLevel]
        else {
            return nil
        }

        // A nonsensical indentation must not turn malformed remote data into
        // an unbounded allocation. Real command-line indentation is tiny.
        let indentationCount = max(0, min(level.indentation, 10000))
        let indentation = String(repeating: " ", count: indentationCount)
        let prefix = level.firstCharacter + level.prompt + indentation
        let content = level.content.string
        let caret = content.normalizedIndex(utf8Offset: level.position)

        var displayedContent = content
        if let specialCharacter = level.specialCharacter {
            let suffixStart = !specialCharacter.shift && caret < content.endIndex
                ? content.index(after: caret)
                : caret
            displayedContent = String(content[..<caret])
                + specialCharacter.character
                + String(content[suffixStart...])
        }

        let contentCaretOffset = content[..<caret].utf16.count
        return CommandLinePresentation(
            blockLines: blockLines.map(\.string),
            command: prefix + displayedContent,
            caretUTF16Offset: prefix.utf16.count + contentCaretOffset
        )
    }

    mutating func receive(_ event: UIEvent) {
        switch event {
        case let .cmdlineShow(content, position, firstCharacter, prompt, indentation, level):
            levels[level] = Level(
                content: content,
                position: position,
                firstCharacter: firstCharacter,
                prompt: prompt,
                indentation: indentation,
                specialCharacter: nil
            )

        case let .cmdlinePosition(position, level):
            levels[level]?.position = position

        case let .cmdlineSpecialCharacter(character, shift, level):
            levels[level]?.specialCharacter = SpecialCharacter(character: character, shift: shift)

        case let .cmdlineHide(level):
            if let level = level {
                levels.removeValue(forKey: level)
            } else if let activeLevel = levels.keys.max() {
                levels.removeValue(forKey: activeLevel)
            }

        case let .cmdlineBlockShow(lines):
            blockLines = lines

        case let .cmdlineBlockAppend(line):
            blockLines.append(line)

        case .cmdlineBlockHide:
            blockLines = []

        default:
            break
        }
    }
}

private extension String {
    /// Returns the character boundary at or before a clamped UTF-8 byte offset.
    ///
    /// Iterating by `Character` also prevents placing the HUD caret inside a
    /// decomposed grapheme, even when the byte offset points at a valid scalar.
    func normalizedIndex(utf8Offset: Int) -> String.Index {
        let target = max(0, min(utf8Offset, utf8.count))
        var index = startIndex
        var consumedBytes = 0

        while index < endIndex {
            let nextIndex = self.index(after: index)
            let characterBytes = self[index ..< nextIndex].utf8.count
            guard consumedBytes + characterBytes <= target else {
                break
            }

            index = nextIndex
            consumedBytes += characterBytes
        }

        return index
    }
}
