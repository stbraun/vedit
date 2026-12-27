import AppKit
import SwiftUI
import Testing
@testable import VEdit

/// Real mouse events sent to a hosted `TimelineView`.
@MainActor
@Suite(.serialized, .enabled(if: Fixtures.available))
struct TimelineClickTests {
    private static let width: CGFloat = 1000

    /// Clicks the clip track at `fraction` of the timeline's length.
    private func click(_ window: NSWindow, at fraction: Double) async throws {
        let inset: CGFloat = 12
        // The clip track is at the bottom of the view; y counts from the window's bottom.
        let point = NSPoint(x: inset + (Self.width - 2 * inset) * fraction, y: 60)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            window.sendEvent(event)
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func host(_ project: EditorProject) async throws -> NSWindow {
        let view = NSHostingView(rootView: TimelineView()
            .environment(project).environment(PlayerController()).environment(TrimPreview())
            .frame(width: Self.width))
        view.frame = NSRect(origin: .zero, size: NSSize(width: Self.width, height: view.fittingSize.height))
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        window.orderBack(nil)
        try await Task.sleep(for: .milliseconds(500))
        return window
    }

    @Test("Every image on the timeline can be selected with a click")
    func selectsEveryImage() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.photo, Fixtures.logo, Fixtures.photo])
        try #require(project.clips.count == 3)
        let window = try await host(project)
        defer { window.close() }

        for index in [1, 2, 0] {
            try await click(window, at: (Double(index) + 0.5) / 3)
            #expect(project.selectedIndex == index)
        }
    }

    @Test("Short clips after or before a long one can be selected")
    func selectsClipsOfDifferentLengths() async throws {
        let project = EditorProject()
        await project.open(urls: [Fixtures.photo, Fixtures.sample, Fixtures.photo])  // 5 s, 10 s, 5 s
        try #require(project.clips.count == 3)
        let window = try await host(project)
        defer { window.close() }

        for (index, fraction) in [(2, 0.9), (1, 0.5), (0, 0.1)] {
            try await click(window, at: fraction)
            #expect(project.selectedIndex == index)
        }
    }
}
