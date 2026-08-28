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

import AppKit
import Combine
import Foundation
import Nvim
import Toolkit

public protocol MainMediatorDelegate: AnyObject {
    func mainMediator(_ mediator: MainMediator, didFailWithError error: Error)
}

private typealias BundleID = String

protocol CommandLinePresentationActivating: AnyObject {
    func setCommandLinePresentationActive(_ active: Bool)
}

extension AppMediator: CommandLinePresentationActivating {}

/// Selects the only application allowed to use the shared command-line HUD.
/// Keeping this policy independent from `NSWorkspace` makes activation and
/// deactivation cleanup deterministic to test without live applications.
final class CommandLinePresentationCoordinator {
    private weak var activeSource: CommandLinePresentationActivating?

    func activate(_ source: CommandLinePresentationActivating?) {
        guard !isSameSource(activeSource, source) else {
            return
        }

        activeSource?.setCommandLinePresentationActive(false)
        activeSource = source
        source?.setCommandLinePresentationActive(true)
    }

    func deactivate(_ source: CommandLinePresentationActivating) {
        guard isSameSource(activeSource, source) else {
            return
        }

        activeSource?.setCommandLinePresentationActive(false)
        activeSource = nil
    }

    func clear() {
        activeSource?.setCommandLinePresentationActive(false)
        activeSource = nil
    }

    private func isSameSource(
        _ lhs: CommandLinePresentationActivating?,
        _ rhs: CommandLinePresentationActivating?
    ) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (lhs?, rhs?):
            return lhs === rhs
        default:
            return false
        }
    }
}

public final class MainMediator {
    public weak var delegate: MainMediatorDelegate?

    private let bundleIDs: [BundleID]
    private let logger: Logger?
    private let appMediatorFactory: AppMediator.Factory
    private var apps: [pid_t: AppMediator] = [:]
    private let commandLinePresentationCoordinator = CommandLinePresentationCoordinator()
    private weak var activeAppMediator: AppMediator?
    private var subscriptions: Set<AnyCancellable> = []

    private lazy var appDelegates: [BundleID: AppMediatorDelegate] = [
        "com.apple.dt.Xcode": XcodeAppMediatorDelegate(delegate: self, logger: logger?.domain("xcode")),
    ]

    public init(
        bundleIDs: [String],
        logger: Logger?,
        appMediatorFactory: @escaping AppMediator.Factory
    ) {
        self.bundleIDs = bundleIDs
        self.logger = logger
        self.appMediatorFactory = appMediatorFactory
    }

    public func start() throws {
        precondition(Thread.isMainThread)

        if let app = NSWorkspace.shared.frontmostApplication, app.isFinishedLaunching {
            didActivateApp(app)
        }

        NSWorkspace.shared
            .didLaunchApplicationPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                _ = self?.mediator(of: $0)
            }
            .store(in: &subscriptions)

        NSWorkspace.shared
            .didActivateApplicationPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.didActivateApp($0)
            }
            .store(in: &subscriptions)

        NSWorkspace.shared
            .didDeactivateApplicationPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.didDeactivateApp($0)
            }
            .store(in: &subscriptions)

        NSWorkspace.shared
            .didTerminateApplicationPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in
                self?.terminate(app: $0)
            }
            .store(in: &subscriptions)
    }

    public func stop() {
        precondition(Thread.isMainThread)

        commandLinePresentationCoordinator.clear()
        activeAppMediator = nil

        for (_, app) in apps {
            app.stop()
        }

        subscriptions = []
        apps = [:]
    }

    public func handle(_ event: InputEvent) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            commandLinePresentationCoordinator.clear()
            activeAppMediator = nil
            return false
        }

        // Keep presentation gating correct even if the global event tap sees
        // the first input before NSWorkspace publishes the activation change.
        didActivateApp(app)
        return activeAppMediator?.handle(event) ?? false
    }

    private func didActivateApp(_ app: NSRunningApplication) {
        let nextMediator = mediator(of: app)
        guard activeAppMediator !== nextMediator else {
            return
        }

        // Always clear the previous application's HUD before selecting the
        // next source. Unsupported applications produce `nil` here, which
        // also guarantees that no ShadowVim command line remains visible.
        commandLinePresentationCoordinator.activate(nextMediator)
        activeAppMediator = nextMediator
    }

    private func didDeactivateApp(_ app: NSRunningApplication) {
        precondition(Thread.isMainThread)
        guard
            let mediator = apps[app.processIdentifier],
            activeAppMediator === mediator
        else {
            return
        }

        commandLinePresentationCoordinator.deactivate(mediator)
        activeAppMediator = nil
    }

    private func mediator(of app: NSRunningApplication) -> AppMediator? {
        precondition(Thread.isMainThread)

        guard
            app.isFinishedLaunching,
//            app.bundleURL?.path.contains("Xcode-beta") == true,
            let id = app.bundleIdentifier,
            bundleIDs.contains(id)
        else {
            return nil
        }

        if let mediator = apps[app.processIdentifier] {
            return mediator
        }

        let mediator = appMediatorFactory(app)
        mediator.delegate = appDelegates[id] ?? self
        Task {
            await mediator.start()
        }
        apps[app.processIdentifier] = mediator
        return mediator
    }

    private func terminate(app: NSRunningApplication) {
        precondition(Thread.isMainThread)
        guard let mediator = apps.removeValue(forKey: app.processIdentifier) else {
            return
        }
        if activeAppMediator === mediator {
            commandLinePresentationCoordinator.deactivate(mediator)
            activeAppMediator = nil
        }
        mediator.stop()
    }
}

extension MainMediator: AppMediatorDelegate {
    public func appMediator(_ mediator: AppMediator, didFailWithError error: Error) {
        delegate?.mainMediator(self, didFailWithError: error)
    }
}
