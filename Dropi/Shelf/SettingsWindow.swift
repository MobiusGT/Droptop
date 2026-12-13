import AppKit
import CoreGraphics
import Foundation
import QuartzCore
import SwiftUI

final class SettingsWindow: NSPanel {
    /// Regular Desktop Space behavior: anchored to the Space where Settings was opened.
    /// Never uses `.canJoinAllSpaces`.
    static let desktopCollectionBehavior: NSWindow.CollectionBehavior = [.ignoresCycle]

    /// Temporary Full-Screen Space overlay behavior: appears over an active full-screen app
    /// without switching Spaces, and is stripped immediately when the user clicks back into
    /// the full-screen app. Never uses `.canJoinAllSpaces`.
    static let fullScreenOverlayCollectionBehavior: NSWindow.CollectionBehavior = [
        .fullScreenAuxiliary,
        .moveToActiveSpace,
        .ignoresCycle
    ]

    var allowsKeyStatus: Bool = false
    private(set) var isPresentedOverFullScreenSpace: Bool = false

    private var fullScreenPresentationTimestamp: CFTimeInterval = 0
    private var resignKeyObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var workspaceAppActivateObserver: NSObjectProtocol?
    private var workspaceSpaceChangeObserver: NSObjectProtocol?
    private var outsideClickMonitor: Any?

    init() {
        let rect = NSRect(
            x: 0,
            y: 0,
            width: Constants.Shelf.settingsWidth,
            height: Constants.Shelf.settingsHeight
        )
        super.init(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        level = .floating
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = Self.desktopCollectionBehavior
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        appearance = AppSettings.shared.shelfTheme.nsAppearance

        let rootView = SettingsView(
            settings: AppSettings.shared,
            onClose: { [weak self] in
                self?.exitFullScreenPresentationState()
                self?.allowsKeyStatus = false
                self?.orderOut(nil)
            },
            onKeyFocusChange: { [weak self] allowKey in
                guard let self else { return }
                self.allowsKeyStatus = allowKey
                if allowKey {
                    self.makeKey()
                } else if !self.isPresentedOverFullScreenSpace, self.isKeyWindow {
                    self.resignKey()
                }
            }
        )

        let hosting = NSHostingView(rootView: rootView)
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = Constants.Shelf.cornerRadius
        hosting.layer?.masksToBounds = true
        contentView = hosting
    }

    override var canBecomeKey: Bool {
        (allowsKeyStatus || isPresentedOverFullScreenSpace) && isVisible
    }

    override var canBecomeMain: Bool { false }

    override func close() {
        exitFullScreenPresentationState()
        allowsKeyStatus = false
        super.close()
    }

    func teardown() {
        exitFullScreenPresentationState()
        allowsKeyStatus = false
        isReleasedWhenClosed = false
        orderOut(nil)
        close()
    }

    func showCentered(on screen: NSScreen) {
        let visible = screen.visibleFrame
        let size = frame.size
        let rawFrame = NSRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
        let clampedFrame = DisplayGeometry.clampShelfFrame(
            rawFrame,
            toVisibleFrame: visible,
            margin: Constants.Shelf.edgeMargin
        )

        // Detach from any non-active Space first so opening Settings NEVER pulls the user
        // back to a different Space.
        if isVisible && !isOnActiveSpace {
            orderOut(nil)
        }

        if Self.isFullScreenAppActive(on: screen) {
            presentTemporarilyOverFullScreenSpace(at: clampedFrame.origin)
        } else {
            presentOnDesktopSpace(at: clampedFrame.origin)
        }
    }

    // MARK: - Space-Aware Presentation

    private func presentOnDesktopSpace(at origin: NSPoint) {
        exitFullScreenPresentationState()
        setFrameOrigin(origin)
        orderFrontRegardless()
    }

    private func presentTemporarilyOverFullScreenSpace(at origin: NSPoint) {
        tearDownFullScreenDismissalObservers()
        isPresentedOverFullScreenSpace = true
        fullScreenPresentationTimestamp = CACurrentMediaTime()
        level = .statusBar
        collectionBehavior = Self.fullScreenOverlayCollectionBehavior

        setFrameOrigin(origin)
        orderFrontRegardless()
        makeKey()

        installFullScreenDismissalObservers()
    }

    /// Strips `.fullScreenAuxiliary` and `.moveToActiveSpace` and orders the panel behind
    /// without activating so macOS returns Settings to the nearest regular Desktop Space
    /// without pulling the user out of the active full-screen app.
    func returnToDesktopSpaceFromFullScreen() {
        guard isPresentedOverFullScreenSpace else { return }
        isPresentedOverFullScreenSpace = false
        tearDownFullScreenDismissalObservers()
        allowsKeyStatus = false

        collectionBehavior.subtract([.fullScreenAuxiliary, .moveToActiveSpace, .canJoinAllSpaces])
        collectionBehavior = Self.desktopCollectionBehavior
        level = .floating
        orderBack(nil)
    }

    private func exitFullScreenPresentationState() {
        isPresentedOverFullScreenSpace = false
        tearDownFullScreenDismissalObservers()
        collectionBehavior.subtract([.fullScreenAuxiliary, .moveToActiveSpace, .canJoinAllSpaces])
        collectionBehavior = Self.desktopCollectionBehavior
        level = .floating
    }

    // MARK: - Full-Screen Dismissal Observers

    private func installFullScreenDismissalObservers() {
        if resignKeyObserver == nil {
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: self,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.returnToDesktopSpaceFromFullScreen()
                }
            }
        }

        if resignActiveObserver == nil {
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: NSApp,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.returnToDesktopSpaceFromFullScreen()
                }
            }
        }

        if workspaceAppActivateObserver == nil {
            workspaceAppActivateObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let activatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                MainActor.assumeIsolated {
                    self?.handleWorkspaceApplicationActivated(pid: activatedPID)
                }
            }
        }

        if workspaceSpaceChangeObserver == nil {
            workspaceSpaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.returnToDesktopSpaceFromFullScreen()
                }
            }
        }

        if outsideClickMonitor == nil {
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(
                matching: [.leftMouseDown, .rightMouseDown]
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleGlobalMouseDownWhileOverFullScreen()
                }
            }
        }
    }

    private func tearDownFullScreenDismissalObservers() {
        if let resignKeyObserver {
            NotificationCenter.default.removeObserver(resignKeyObserver)
            self.resignKeyObserver = nil
        }
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        if let workspaceAppActivateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceAppActivateObserver)
            self.workspaceAppActivateObserver = nil
        }
        if let workspaceSpaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceSpaceChangeObserver)
            self.workspaceSpaceChangeObserver = nil
        }
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    private func handleWorkspaceApplicationActivated(pid: pid_t?) {
        guard isPresentedOverFullScreenSpace else { return }
        if let pid, pid != ProcessInfo.processInfo.processIdentifier {
            returnToDesktopSpaceFromFullScreen()
        }
    }

    private func handleGlobalMouseDownWhileOverFullScreen() {
        guard isPresentedOverFullScreenSpace else { return }
        guard CACurrentMediaTime() - fullScreenPresentationTimestamp >= 0.08 else { return }
        if !frame.contains(NSEvent.mouseLocation) {
            returnToDesktopSpaceFromFullScreen()
        }
    }

    // MARK: - Full-Screen Space Detection

    private static func isFullScreenAppActive(on screen: NSScreen) -> Bool {
        let screens = NSScreen.screens
        guard let primaryMaxY = DisplayGeometry.primaryScreenMaxY(from: screens) else {
            return NSApp.currentSystemPresentationOptions.contains(.fullScreen)
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return NSApp.currentSystemPresentationOptions.contains(.fullScreen)
        }

        let display = DisplayDescriptor(
            id: 0,
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            isPrimary: screens.first == screen
        )
        let safeAreaTop = screen.safeAreaInsets.top

        for info in windowList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else {
                continue
            }
            let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t ?? 0
            guard ownerPID != ownPID else { continue }

            guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let quartzBounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary) else {
                continue
            }

            let cocoaBounds = DisplayGeometry.cocoaRect(
                fromQuartz: quartzBounds,
                primaryScreenMaxY: primaryMaxY
            )
            if DisplayGeometry.isFullScreenWindowFrame(
                cocoaBounds,
                on: display,
                safeAreaTopInset: safeAreaTop
            ) {
                return true
            }
        }

        return NSApp.currentSystemPresentationOptions.contains(.fullScreen)
    }
}
