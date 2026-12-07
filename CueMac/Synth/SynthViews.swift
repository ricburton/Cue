//
//  SynthViews.swift
//  CueMac
//
//  The synth layer for the player: a Metal view driven by the engine, a brief
//  name label when the visual or colours change, and the Visuals menu.
//

import AppKit
import AVFoundation
import MetalKit
import SwiftUI

extension SynthEngine {
    /// One engine for the app; nil only if Metal is unavailable.
    static let shared: SynthEngine? = SynthEngine()
}

/// Drop-in for the player's visual layer slot. Shown for audio-only mixes; video mixes play clean.
struct SynthLayer: View {
    let player: AVPlayer
    let mixID: String?
    let mixTitle: String
    /// The player's own controls are showing.
    var chromeVisible = false

    var body: some View {
        if let engine = SynthEngine.shared {
            SynthLayerContent(engine: engine, player: player, mixID: mixID, mixTitle: mixTitle, chromeVisible: chromeVisible)
        }
    }
}

private struct SynthLayerContent: View {
    @ObservedObject var engine: SynthEngine
    let player: AVPlayer
    let mixID: String?
    let mixTitle: String
    let chromeVisible: Bool
    @State private var labelVisible = false
    @State private var hideLabel: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.clear
            if engine.isEnabled {
                SynthMetalView(engine: engine)
                    .transition(.opacity)
                SynthNameLabel(index: engine.visualIndex, name: engine.visual.name, palette: engine.paletteName,
                               autoCycle: engine.autoCycle)
                    .opacity(labelVisible ? 1 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 28)
                    .padding(.bottom, chromeVisible ? 150 : 34)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: engine.isEnabled)
        .animation(.easeOut(duration: 0.25), value: labelVisible)
        .animation(.easeInOut(duration: 0.25), value: chromeVisible)
        .allowsHitTesting(false)
        // The audio tap only exists while the synth is on screen.
        .onAppear { if engine.isEnabled { start() } }
        .onDisappear { engine.unbind() }
        .onChange(of: engine.isEnabled) { _, on in on ? start() : engine.unbind() }
        .onChange(of: mixID) { _, id in engine.setMix(id: id, title: mixTitle) }
        .onChange(of: engine.labelToken) { _, _ in flashLabel() }
    }

    private func start() {
        engine.bind(to: player)
        engine.setMix(id: mixID, title: mixTitle)
        flashLabel()
    }

    private func flashLabel() {
        labelVisible = true
        hideLabel?.cancel()
        hideLabel = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            labelVisible = false
        }
    }
}

/// "07 / 20  Magnetosphere · Lagoon", shown for a moment after a flick.
private struct SynthNameLabel: View {
    let index: Int
    let name: String
    let palette: String
    let autoCycle: Bool

    var body: some View {
        HStack(spacing: 10) {
            Text(String(format: "%02d / %02d", index + 1, SynthVisuals.all.count))
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.6))
            Text(name)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
            Text(palette + (autoCycle ? " · Auto" : ""))
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.black.opacity(0.45), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.12)))
    }
}

// MARK: - Metal

struct SynthMetalView: NSViewRepresentable {
    let engine: SynthEngine

    func makeCoordinator() -> Coordinator { Coordinator(engine: engine) }

    func makeNSView(context: Context) -> SynthMTKView {
        let view = SynthMTKView(frame: .zero, device: engine.device)
        view.colorPixelFormat = .bgra8Unorm
        #if DEBUG
        view.framebufferOnly = SynthDebug.snapshotInterval == nil
        #else
        view.framebufferOnly = true
        #endif
        view.preferredFramesPerSecond = 60
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        view.delegate = context.coordinator
        #if DEBUG
        // Snapshot runs happen with the window in the background, where the view gets no drawables
        // (asking for one blocks): render off screen from a timer instead and leave the view paused.
        if SynthDebug.snapshotInterval != nil {
            view.isPaused = true
            _ = SynthDebug.snapshotActivity
            let engine = engine
            context.coordinator.timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak view] _ in
                MainActor.assumeIsolated {
                    guard let size = view?.drawableSize else { return }
                    engine.drawOffscreen(width: max(Int(size.width), 1280), height: max(Int(size.height), 720),
                                         hostTime: CACurrentMediaTime())
                }
            }
        }
        #endif
        return view
    }

    static func dismantleNSView(_ view: SynthMTKView, coordinator: Coordinator) {
        coordinator.timer?.invalidate()
    }

    func updateNSView(_ view: SynthMTKView, context: Context) {}

    final class Coordinator: NSObject, MTKViewDelegate {
        let engine: SynthEngine
        var timer: Timer?
        init(engine: SynthEngine) { self.engine = engine }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            #if DEBUG
            if SynthDebug.snapshotInterval != nil { return }   // snapshot runs render off screen (see makeNSView)
            #endif
            guard let drawable = view.currentDrawable else { return }
            engine.draw(in: drawable.texture, drawable: drawable, hostTime: CACurrentMediaTime())
        }
    }
}

/// Never takes focus or clicks: the player underneath keeps its gestures and shortcuts.
final class SynthMTKView: MTKView {
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - Menu

/// The Visuals menu. Plain-key shortcuts only exist while an audio-only mix is on screen (the synth
/// never covers video mixes), like Playback's.
struct SynthCommands: Commands {
    /// An audio-only mix is open and can take shortcuts.
    let hasMix: Bool

    var body: some Commands {
        CommandMenu("Visuals") {
            if let engine = SynthEngine.shared {
                SynthMenuItems(engine: engine, hasMix: hasMix)
            }
        }
    }
}

private struct SynthMenuItems: View {
    @ObservedObject var engine: SynthEngine
    let hasMix: Bool

    private func key(_ key: KeyEquivalent) -> KeyboardShortcut? {
        hasMix ? KeyboardShortcut(key, modifiers: []) : nil
    }

    var body: some View {
        Toggle("Show Visuals", isOn: $engine.isEnabled)
            .keyboardShortcut(key("v"))
        Divider()
        Button("Next Visual") { engine.nextVisual() }
            .keyboardShortcut(key(.downArrow))
            .disabled(!engine.isEnabled || !hasMix)
        Button("Previous Visual") { engine.previousVisual() }
            .keyboardShortcut(key(.upArrow))
            .disabled(!engine.isEnabled || !hasMix)
        Picker("Visual", selection: Binding(get: { engine.visualIndex }, set: { engine.select($0) })) {
            ForEach(Array(SynthVisuals.all.enumerated()), id: \.offset) { index, visual in
                Text(String(format: "%02d  %@", index + 1, visual.name)).tag(index)
            }
        }
        .disabled(!engine.isEnabled)
        Divider()
        Button("Next Colours (\(engine.paletteName))") { engine.nextPalette() }
            .keyboardShortcut(key("c"))
            .disabled(!engine.isEnabled || !hasMix)
        Toggle("Auto-Cycle Visuals", isOn: $engine.autoCycle)
            .keyboardShortcut(key("a"))
            .disabled(!engine.isEnabled)
    }
}
