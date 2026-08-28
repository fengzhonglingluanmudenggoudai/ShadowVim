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

import Cocoa
import Foundation
import Mediator
import SwiftUI

/// Presents Neovim's external command line without activating ShadowVim or
/// accepting keyboard input.
final class CmdlineController: CommandLinePresenting {
    fileprivate static let width: CGFloat = 720

    private let window: PassiveCmdlinePanel
    private let hostingView: NSHostingView<CmdlineView>

    init() {
        let initialPresentation = CommandLinePresentation(
            blockLines: [],
            command: "",
            caretUTF16Offset: 0
        )
        hostingView = NSHostingView(rootView: CmdlineView(presentation: initialPresentation))
        window = PassiveCmdlinePanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 52),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        setupWindow()
    }

    private func setupWindow() {
        window.backgroundColor = .clear
        window.canHide = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.isMovable = false
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.animationBehavior = .none

        hostingView.autoresizingMask = [.height, .width]
        window.contentView = hostingView
    }

    func present(commandLine: CommandLinePresentation?) {
        precondition(Thread.isMainThread)

        guard let commandLine = commandLine else {
            window.orderOut(nil)
            return
        }

        hostingView.rootView = CmdlineView(presentation: commandLine)
        hostingView.frame.size = NSSize(width: Self.width, height: 1)
        hostingView.layoutSubtreeIfNeeded()

        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: Self.width, height: 600)
        let contentHeight = max(52, min(hostingView.fittingSize.height, screenFrame.height / 2))
        let frame = NSRect(
            x: screenFrame.midX - Self.width / 2,
            y: screenFrame.minY + 72,
            width: Self.width,
            height: contentHeight
        )
        window.setFrame(frame, display: true)

        // `orderFrontRegardless()` does not make this non-activating panel key,
        // even while the menu-bar-only ShadowVim application is hidden.
        window.orderFrontRegardless()
    }
}

private final class PassiveCmdlinePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct CmdlineView: View {
    let presentation: CommandLinePresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Array(presentation.blockLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !presentation.blockLines.isEmpty {
                Divider()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    Text(commandBeforeCaret)
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(width: 2, height: 18)
                    Text(commandAfterCaret)
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(.system(size: 14, weight: .regular, design: .monospaced))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: CmdlineController.width, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(accessibilityText))
    }

    private var commandBeforeCaret: String {
        String(presentation.command[..<caretIndex])
    }

    private var commandAfterCaret: String {
        String(presentation.command[caretIndex...])
    }

    /// Defensively normalizes the presentation offset in case a future
    /// presenter source supplies a non-character UTF-16 position.
    private var caretIndex: String.Index {
        let target = max(0, min(presentation.caretUTF16Offset, presentation.command.utf16.count))
        var index = presentation.command.startIndex
        var consumedUnits = 0

        while index < presentation.command.endIndex {
            let nextIndex = presentation.command.index(after: index)
            let characterUnits = presentation.command[index ..< nextIndex].utf16.count
            guard consumedUnits + characterUnits <= target else {
                break
            }
            index = nextIndex
            consumedUnits += characterUnits
        }
        return index
    }

    private var accessibilityText: String {
        (presentation.blockLines + [presentation.command]).joined(separator: "\n")
    }
}
