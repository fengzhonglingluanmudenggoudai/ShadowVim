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

/// A mediated Xcode editor which can participate in Nvim-driven navigation.
protocol BufferNavigationDestination: AnyObject {
    var navigationBufferHandle: BufferHandle { get }

    /// Applies the Nvim changes accumulated for the current redraw frame.
    func applyPendingNvimChanges()

    /// Attempts to focus the associated Xcode source editor.
    func focusForNavigation() -> Bool

    /// Restores this buffer as Nvim's current buffer after failed navigation.
    func reactivateInNvim()
}

/// Coordinates current-buffer changes with Xcode editor focus.
///
/// Nvim can emit several mode, cursor, and `BufEnter` notifications in one
/// redraw frame. This coordinator keeps only the latest distinct destination
/// and does not focus it until `flush`, after every buffer has first applied
/// its pending mode and cursor state.
final class BufferNavigationCoordinator {
    typealias Destinations = () -> [any BufferNavigationDestination]
    typealias ApplicationFocus = () -> Bool
    typealias DidNavigate = (BufferHandle) -> Void

    private let destinations: Destinations
    private let isApplicationFocused: ApplicationFocus
    private let ringBell: () -> Void
    private let didNavigate: DidNavigate

    private(set) var focusedBufferHandle: BufferHandle?
    private(set) var pendingBufferHandle: BufferHandle?

    private var isApplicationActive = false
    private var isXcodeFocusChangeInProgress = false
    private var lastObservedNvimBufferHandle: BufferHandle?
    private var expectedProgrammaticFocusHandle: BufferHandle?

    init(
        destinations: @escaping Destinations,
        isApplicationFocused: @escaping ApplicationFocus,
        ringBell: @escaping () -> Void,
        didNavigate: @escaping DidNavigate
    ) {
        self.destinations = destinations
        self.isApplicationFocused = isApplicationFocused
        self.ringBell = ringBell
        self.didNavigate = didNavigate
    }

    /// Enables navigation only while this mediator owns the active supported
    /// application.
    func setApplicationActive(_ active: Bool) {
        isApplicationActive = active
        if !active {
            clearPendingNavigation()
        }
    }

    /// Marks an Accessibility focus change as originating in Xcode. Nvim
    /// buffer entries emitted while Xcode activates the matching buffer must
    /// not be echoed back into another Accessibility focus request.
    func xcodeWillChangeFocus(toKnownBuffer _: BufferHandle?) {
        clearPendingNavigation()
        isXcodeFocusChangeInProgress = true
        expectedProgrammaticFocusHandle = nil

        // The handle is intentionally not adopted until Nvim activation
        // succeeds. While activation is in progress all observed buffer
        // entries are suppressed, and completion records the final handle.
    }

    func xcodeDidChangeFocus(to handle: BufferHandle) {
        isXcodeFocusChangeInProgress = false
        focusedBufferHandle = handle
        lastObservedNvimBufferHandle = handle
        pendingBufferHandle = nil
    }

    func xcodeFocusChangeDidFail() {
        isXcodeFocusChangeInProgress = false
        pendingBufferHandle = nil
    }

    /// Consumes the Accessibility notification caused by a successful
    /// Nvim-driven focus request. The caller must not activate or synchronize
    /// the buffer in response to this notification.
    func consumeProgrammaticXcodeFocus(to handle: BufferHandle) -> Bool {
        guard expectedProgrammaticFocusHandle == handle else {
            return false
        }

        expectedProgrammaticFocusHandle = nil
        focusedBufferHandle = handle
        pendingBufferHandle = nil
        return true
    }

    func xcodeDidUnfocus() {
        focusedBufferHandle = nil
        lastObservedNvimBufferHandle = nil
        clearPendingNavigation()
    }

    /// Receives the current buffer captured with mode and cursor state. This is
    /// called for `BufEnter` as well as cursor and mode events, so duplicate
    /// reports from one switch are intentionally coalesced.
    func nvimCurrentBufferDidChange(to handle: BufferHandle) {
        guard handle != lastObservedNvimBufferHandle else {
            return
        }
        lastObservedNvimBufferHandle = handle

        guard
            isApplicationActive,
            !isXcodeFocusChangeInProgress,
            let focusedBufferHandle = focusedBufferHandle
        else {
            pendingBufferHandle = nil
            return
        }

        guard handle != focusedBufferHandle else {
            // A -> B -> A in one redraw frame ends where Xcode already is.
            pendingBufferHandle = nil
            return
        }

        pendingBufferHandle = handle
    }

    /// Applies the redraw frame and then performs at most one focus request.
    func nvimDidFlush() {
        let currentDestinations = destinations()

        // Buffer state flush applies the destination's mode-derived selection.
        // This must happen before requesting Accessibility focus.
        for destination in currentDestinations {
            destination.applyPendingNvimChanges()
        }

        guard let destinationHandle = pendingBufferHandle else {
            return
        }
        pendingBufferHandle = nil

        // Losing application focus between BufEnter and flush silently drops
        // navigation. ShadowVim must never activate an inactive application.
        guard
            isApplicationActive,
            !isXcodeFocusChangeInProgress,
            isApplicationFocused(),
            let sourceHandle = focusedBufferHandle,
            sourceHandle != destinationHandle
        else {
            return
        }

        let source = currentDestinations.first {
            $0.navigationBufferHandle == sourceHandle
        }
        let destination = currentDestinations.first {
            $0.navigationBufferHandle == destinationHandle
        }

        guard
            let destination = destination,
            destination.focusForNavigation()
        else {
            ringBell()
            source?.reactivateInNvim()
            return
        }

        focusedBufferHandle = destinationHandle
        expectedProgrammaticFocusHandle = destinationHandle
        didNavigate(destinationHandle)
    }

    func stop() {
        isApplicationActive = false
        focusedBufferHandle = nil
        lastObservedNvimBufferHandle = nil
        clearPendingNavigation()
    }

    private func clearPendingNavigation() {
        pendingBufferHandle = nil
        isXcodeFocusChangeInProgress = false
        expectedProgrammaticFocusHandle = nil
    }
}
