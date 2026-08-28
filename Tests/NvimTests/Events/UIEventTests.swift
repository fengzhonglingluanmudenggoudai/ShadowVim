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
import XCTest

final class UIEventTests: XCTestCase {
    func testDecodesCommandLineShow() {
        let content = text((1, "set "), (2, "number"))
        let events = decode(
            "cmdline_show",
            [content, .int(4), .string(":"), .string("Prompt: "), .int(2), .int(3)]
        )

        XCTAssertEqual(events, [
            .cmdlineShow(
                content: UIAttributedText(chunks: [
                    .init(attrID: 1, text: "set "),
                    .init(attrID: 2, text: "number"),
                ]),
                position: 4,
                firstCharacter: ":",
                prompt: "Prompt: ",
                indentation: 2,
                level: 3
            ),
        ])
    }

    func testDecodesCommandLinePositionSpecialCharacterAndHideVersions() {
        XCTAssertEqual(
            decode("cmdline_pos", [.int(7), .int(2)]),
            [.cmdlinePosition(position: 7, level: 2)]
        )
        XCTAssertEqual(
            decode("cmdline_special_char", [.string("^"), .bool(true), .int(2)]),
            [.cmdlineSpecialCharacter(character: "^", shift: true, level: 2)]
        )
        XCTAssertEqual(
            decode("cmdline_hide", [.int(2)]),
            [.cmdlineHide(level: 2)]
        )
        XCTAssertEqual(
            decode("cmdline_hide", [.int(2), .bool(true)]),
            [.cmdlineHide(level: 2)]
        )
    }

    func testDecodesCommandLineBlockEvents() {
        let line1 = text((1, ":function "), (2, "Foo()"))
        let line2 = text((3, ":  echo \"foo\""))

        XCTAssertEqual(
            decode("cmdline_block_show", [.array([line1, line2])]),
            [.cmdlineBlockShow(lines: [
                UIAttributedText(chunks: [
                    .init(attrID: 1, text: ":function "),
                    .init(attrID: 2, text: "Foo()"),
                ]),
                UIAttributedText(chunks: [
                    .init(attrID: 3, text: ":  echo \"foo\""),
                ]),
            ])]
        )
        XCTAssertEqual(
            decode("cmdline_block_append", [text((4, ":endfunction"))]),
            [.cmdlineBlockAppend(line: UIAttributedText(chunks: [
                .init(attrID: 4, text: ":endfunction"),
            ]))]
        )
        XCTAssertEqual(decode("cmdline_block_hide", []), [.cmdlineBlockHide])
    }

    func testAcceptsNewerPromptAndHighlightFields() {
        let events = decode(
            "cmdline_show",
            [text((1, "quit")), .int(4), .string(":"), .bool(false), .int(0), .int(1), .int(99)]
        )

        XCTAssertEqual(events, [
            .cmdlineShow(
                content: UIAttributedText(chunks: [.init(attrID: 1, text: "quit")]),
                position: 4,
                firstCharacter: ":",
                prompt: "",
                indentation: 0,
                level: 1
            ),
        ])
    }

    func testBatchedPayloadKeepsValidTuplesAroundMalformedData() {
        let payload: [Value] = [
            .string("cmdline_pos"),
            .array([.int(1), .int(1)]),
            .string("not an argument tuple"),
            .array([.string("bad position"), .int(1)]),
            .array([.int(5), .int(2)]),
        ]

        XCTAssertEqual(UIEvent.decode(payload: payload), [
            .cmdlinePosition(position: 1, level: 1),
            .cmdlinePosition(position: 5, level: 2),
        ])
    }

    func testRedrawBatchKeepsValidEventsAroundMalformedPayloads() {
        let payloads: [Value] = [
            .array([.string("cmdline_pos"), .array([.int(2), .int(1)])]),
            .string("not an event payload"),
            .array([.string("unknown_event"), .array([])]),
            .array([.string("cmdline_block_hide"), .array([])]),
        ]

        XCTAssertEqual(UIEvent.decodeRedraw(payloads), [
            .cmdlinePosition(position: 2, level: 1),
            .cmdlineBlockHide,
        ])
    }

    func testMalformedAndUnknownPayloadsAreIgnored() {
        XCTAssertEqual(UIEvent.decode(payload: []), [])
        XCTAssertEqual(UIEvent.decode(payload: [.int(1), .array([])]), [])
        XCTAssertEqual(decode("unknown_event", []), [])
        XCTAssertEqual(decode("cmdline_hide", []), [])
        XCTAssertEqual(decode("cmdline_hide", [.int(1), .string("true")]), [])
        XCTAssertEqual(decode("cmdline_special_char", [.string("^"), .string("true"), .int(1)]), [])
        XCTAssertEqual(
            decode("cmdline_block_show", [.array([text((1, "valid")), .array([.string("bad")])])]),
            []
        )
    }

    private func decode(_ name: String, _ params: [Value]) -> [UIEvent] {
        UIEvent.decode(payload: [.string(name), .array(params)])
    }

    private func text(_ chunks: (Int, String)...) -> Value {
        .array(chunks.map { .array([.int($0.0), .string($0.1)]) })
    }
}
