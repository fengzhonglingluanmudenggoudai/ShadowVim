//
//  Copyright © 2023 Mickaël Menu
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

import Combine
import Foundation

public extension Nvim {
    /// Subscribes a new handler for the `redraw` event.
    /// https://neovim.io/doc/user/ui.html
    func redrawPublisher() -> AnyPublisher<UIEvent, NvimError> {
        publisher(
            for: "redraw",
            unpack: { UIEvent.decodeRedraw($0) }
        )
        .flatMap(\.publisher)
        .eraseToAnyPublisher()
    }
}

/// UI update events sent with the `redraw` notification.
///
/// https://neovim.io/doc/user/ui.html#ui-events
public enum UIEvent: Equatable {
    // MARK: Global Events

    // https://neovim.io/doc/user/ui.html#ui-global

    /// Editor mode changed.
    ///
    /// The mode parameter is a string representing the current mode. `idx` is
    /// an index into the array emitted in the `modeInfoSet` event.
    case modeChange(mode: String, idx: Int)

    /// Set mode properties. The current mode is given by the `idx` field of
    /// the `modeChange` event.
    ///
    /// `cursorStyleEnabled` is a boolean indicating if the UI should set the
    /// cursor style
    case modeInfoSet(cursorStyleEnabled: Bool, info: [ModeInfo])

    /// Notify the user with an audible bell.
    case bell

    /// Notify the user with a visual bell.
    case visualBell

    /// Nvim is done redrawing the screen.
    case flush

    // MARK: Cmdline Events

    // https://neovim.io/doc/user/ui.html#ui-cmdline

    /// Display or replace a command line at a recursive `level`.
    case cmdlineShow(
        content: UIAttributedText,
        position: Int,
        firstCharacter: String,
        prompt: String,
        indentation: Int,
        level: Int
    )

    /// Change the UTF-8 byte cursor position of a command line.
    case cmdlinePosition(position: Int, level: Int)

    /// Temporarily display a special character at the command-line cursor.
    case cmdlineSpecialCharacter(character: String, shift: Bool, level: Int)

    /// Hide a command line. Neovim versions before 0.11 omit `level` and hide
    /// the most deeply nested command line.
    case cmdlineHide(level: Int?)

    /// Show multiple lines of context above the active command line.
    case cmdlineBlockShow(lines: [UIAttributedText])

    /// Append one line to the visible command-line block.
    case cmdlineBlockAppend(line: UIAttributedText)

    /// Hide the command-line block.
    case cmdlineBlockHide

    // MARK: Message/Dialog Events

    // https://neovim.io/doc/user/ui.html#ui-messages

    /// Display a message to the user.
    ///
    /// `replaceLast` decides how multiple messages should be displayed:
    ///    - `false` Display the message together with all previous messages
    ///    that are still visible.
    ///    - `true` Replace the message in the most-recent `msgShow` call, but
    ///    any other visible message should still remain.
    case msgShow(kind: UIMessageKind, content: UIAttributedText, replaceLast: Bool)

    /// Clear all messages currently displayed by `msgShow`.
    case msgClear

    /// Decodes every event payload in one redraw notification.
    ///
    /// Payloads are independent so one malformed or unknown event cannot
    /// discard valid siblings from the same redraw batch.
    static func decodeRedraw(_ payloads: [Value]) -> [UIEvent] {
        payloads.flatMap { payload in
            guard let payload = payload.arrayValue else {
                return []
            }
            return decode(payload: payload)
        }
    }

    /// Decodes all argument tuples in a redraw event payload.
    ///
    /// Neovim batches repeated events as `[name, args1, args2, ...]`. Invalid
    /// tuples are deliberately ignored individually so valid siblings survive.
    static func decode(payload: [Value]) -> [UIEvent] {
        guard let key = payload.first?.stringValue else {
            return []
        }

        let arguments = payload.dropFirst()
        if arguments.isEmpty {
            return decode(key: key, params: []).map { [$0] } ?? []
        }

        return arguments.compactMap { argument in
            guard let params = argument.arrayValue else {
                return nil
            }
            return decode(key: key, params: params)
        }
    }

    private static func decode(key: String, params: [Value]) -> UIEvent? {
        switch key {
        case "mode_info_set":
            guard
                params.count == 2,
                let cursorStyleEnabled = params[0].boolValue,
                let info = params[1].arrayValue
            else {
                return nil
            }

            return .modeInfoSet(
                cursorStyleEnabled: cursorStyleEnabled,
                info: info.compactMap { ModeInfo(payload: $0) }
            )

        case "mode_change":
            guard
                params.count == 2,
                let mode = params[0].stringValue,
                let idx = params[1].intValue
            else {
                return nil
            }
            return .modeChange(mode: mode, idx: idx)

        case "bell":
            guard params.isEmpty else {
                return nil
            }
            return .bell

        case "visual_bell":
            guard params.isEmpty else {
                return nil
            }
            return .visualBell

        case "flush":
            guard params.isEmpty else {
                return nil
            }
            return .flush

        case "cmdline_show":
            // Neovim 0.11 added a trailing prompt highlight ID. It is not
            // needed while ext_hlstate is disabled, so accept and ignore it.
            guard
                params.count >= 6,
                let content = UIAttributedText(payload: params[0]),
                let position = params[1].intValue,
                let firstCharacter = params[2].stringValue,
                let prompt = commandLinePrompt(from: params[3]),
                let indentation = params[4].intValue,
                let level = params[5].intValue
            else {
                return nil
            }
            return .cmdlineShow(
                content: content,
                position: position,
                firstCharacter: firstCharacter,
                prompt: prompt,
                indentation: indentation,
                level: level
            )

        case "cmdline_pos":
            guard
                params.count == 2,
                let position = params[0].intValue,
                let level = params[1].intValue
            else {
                return nil
            }
            return .cmdlinePosition(position: position, level: level)

        case "cmdline_special_char":
            guard
                params.count == 3,
                let character = params[0].stringValue,
                let shift = params[1].boolValue,
                let level = params[2].intValue
            else {
                return nil
            }
            return .cmdlineSpecialCharacter(character: character, shift: shift, level: level)

        case "cmdline_hide":
            guard params.count <= 2 else {
                return nil
            }
            if params.isEmpty {
                return .cmdlineHide(level: nil)
            }
            guard let level = params[0].intValue else {
                return nil
            }
            // Neovim 0.11 added a trailing `abort` flag.
            if params.count == 2, params[1].boolValue == nil {
                return nil
            }
            return .cmdlineHide(level: level)

        case "cmdline_block_show":
            guard
                params.count == 1,
                let linePayloads = params[0].arrayValue
            else {
                return nil
            }

            let lines = linePayloads.compactMap { UIAttributedText(payload: $0) }
            guard lines.count == linePayloads.count else {
                return nil
            }
            return .cmdlineBlockShow(lines: lines)

        case "cmdline_block_append":
            guard
                params.count == 1,
                let line = UIAttributedText(payload: params[0])
            else {
                return nil
            }
            return .cmdlineBlockAppend(line: line)

        case "cmdline_block_hide":
            guard params.isEmpty else {
                return nil
            }
            return .cmdlineBlockHide

        case "msg_show":
            guard
                params.count >= 3,
                let kind = params[0].stringValue,
                let content = UIAttributedText(payload: params[1]),
                let replaceLast = params[2].boolValue
            else {
                return nil
            }
            return .msgShow(kind: UIMessageKind(rawValue: kind) ?? .unknown, content: content, replaceLast: replaceLast)

        case "msg_clear":
            guard params.isEmpty else {
                return nil
            }
            return .msgClear

        default:
            return nil
        }
    }

    private static func commandLinePrompt(from value: Value) -> String? {
        if let prompt = value.stringValue {
            return prompt
        }
        // Since Neovim 0.11, a missing prompt is encoded as false.
        if value.boolValue == false {
            return ""
        }
        return nil
    }
}

public enum UIMessageKind: String, Equatable {
    case unknown = ""

    /// `confirm()` or `:confirm` dialog
    case confirm

    /// `:substitute` confirm dialog `:s_c`
    case confirmSub = "confirm_sub"

    /// Error (errors, internal error, `:throw`, ...)
    case emsg

    /// `:echo` message
    case echo

    /// `:echomsg` message
    case echomsg

    /// `:echoerr` message
    case echoerr

    /// Error in `:lua` code
    case luaError = "lua_error"

    /// Error response from `rpcrequest()`
    case rpcError = "rpc_error"

    /// Press-enter prompt after a multiple messages
    case returnPrompt = "return_prompt"

    /// Quickfix navigation message
    case quickfix

    /// Search count message ("S" flag of 'shortmess')
    case searchCount = "search_count"

    /// Warning ("search hit BOTTOM", W10, ...)
    case wmsg
}

public typealias UIAttributeID = Int

/// A string composed of chunks with Nvim attributes.
public struct UIAttributedText: Equatable {
    public struct Chunk: Equatable {
        public let attrID: UIAttributeID
        public let text: String

        public init(attrID: UIAttributeID, text: String) {
            self.attrID = attrID
            self.text = text
        }
    }

    public var chunks: [Chunk] = []

    /// Returns the concatenated chunks, without attribute styling.
    public var string: String {
        chunks.map(\.text).joined()
    }

    public init(chunks: [Chunk]) {
        self.chunks = chunks
    }

    public init?(payload: Value) {
        guard let chunks = payload.arrayValue else {
            return nil
        }

        for chunk in chunks {
            guard
                let chunk = chunk.arrayValue,
                chunk.count >= 2,
                let attrID = chunk[0].intValue,
                let text = chunk[1].stringValue
            else {
                return nil
            }
            self.chunks.append(Chunk(attrID: attrID, text: text))
        }
    }
}

public struct ModeInfo: Equatable {
    /// Mode descriptive name.
    public let name: String

    /// Mode code name.
    public let shortName: String

    public init?(payload: Value) {
        guard
            let dict = payload.dictValue,
            let name = dict[.string("name")]?.stringValue,
            let shortName = dict[.string("short_name")]?.stringValue
        else {
            return nil
        }

        self.name = name
        self.shortName = shortName
    }
}
