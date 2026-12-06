#if os(macOS)
import AppKit
import SwiftUI

/// What the floating recording indicator shows.
@MainActor
final class HUDViewModel: ObservableObject {
    enum Phase: Equatable {
        case listening
        case transcribing
        case message(String, isError: Bool)
    }

    @Published var phase: Phase = .listening
    /// Smoothed input level, 0...1.
    @Published var level: Float = 0
}

/// A small pill near the bottom of the screen. It never takes focus or
/// mouse clicks, so pasting into the app underneath keeps working.
@MainActor
final class HUDController {
    private let model = HUDViewModel()
    private var panel: NSPanel?
    private var hideWork: DispatchWorkItem?
    private var showWork: DispatchWorkItem?

    private static let size = NSSize(width: 260, height: 52)

    /// Shows "Listening" after `delay`, unless something else happens first.
    /// The delay keeps the HUD from flashing when the hotkey turns out to be
    /// part of a shortcut.
    func showListening(after delay: TimeInterval) {
        cancelPending()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.model.level = 0
                self?.present(.listening)
            }
        }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func showTranscribing() {
        cancelPending()
        present(.transcribing)
    }

    func showMessage(_ text: String, isError: Bool, duration: TimeInterval = 2.5) {
        cancelPending()
        present(.message(text, isError: isError))
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.hide() }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    func updateLevel(_ rms: Float) {
        guard panel?.isVisible == true, model.phase == .listening else { return }
        // Speech RMS rarely exceeds ~0.3. Scale up and smooth a bit.
        let target = min(1, rms * 4)
        model.level = model.level * 0.5 + target * 0.5
    }

    func hide() {
        cancelPending()
        panel?.orderOut(nil)
    }

    private func cancelPending() {
        showWork?.cancel()
        showWork = nil
        hideWork?.cancel()
        hideWork = nil
    }

    private func present(_ phase: HUDViewModel.Phase) {
        model.phase = phase
        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.orderFrontRegardless()
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: HUDView(model: model))
        return panel
    }

    /// Bottom-center of the screen the mouse is on.
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let origin = NSPoint(x: frame.midX - Self.size.width / 2, y: frame.minY + 72)
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: true)
    }
}

private struct HUDView: View {
    @ObservedObject var model: HUDViewModel

    var body: some View {
        HStack(spacing: 10) {
            icon
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if model.phase == .listening {
                LevelBars(level: model.level)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12)))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var title: String {
        switch model.phase {
        case .listening: return "Listening"
        case .transcribing: return "Transcribing…"
        case .message(let text, _): return text
        }
    }

    @ViewBuilder private var icon: some View {
        switch model.phase {
        case .listening:
            Circle().fill(.red).frame(width: 10, height: 10)
        case .transcribing:
            ProgressView().controlSize(.small)
        case .message(_, let isError):
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isError ? Color.orange : Color.secondary)
        }
    }
}

/// Five bars that grow with input level, so the user can see the mic works.
private struct LevelBars: View {
    let level: Float
    private let weights: [Float] = [0.5, 0.8, 1, 0.8, 0.5]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(weights.indices, id: \.self) { i in
                Capsule()
                    .fill(Color.primary.opacity(0.7))
                    .frame(width: 3, height: CGFloat(4 + 16 * min(1, level * weights[i])))
            }
        }
        .frame(height: 20)
        .animation(.linear(duration: 0.08), value: level)
    }
}
#endif
