//
//  SynthVisuals.swift
//  CueMac
//
//  The deck: twenty visuals to flick through. Each is a fragment shader in
//  Visuals/<key>.metal named viz_<key>; four of them sit on the GPU particle
//  system (SynthCore.metal).
//

import Foundation

nonisolated struct SynthPostStyle {
    var bloom: Float = 0.5
    var grain: Float = 0.025
    var aberration: Float = 0.2
    var vignette: Float = 0.3
    var scanlines: Float = 0
}

nonisolated struct SynthVisual: Identifiable {
    enum Particles: Int {
        case none = 0, magneto = 1, flow = 2, fireworks = 3, galaxy = 4
    }

    let key: String
    let name: String
    /// One line for the menu tooltip and docs.
    let blurb: String
    var particles: Particles = .none
    var post = SynthPostStyle()

    var id: String { key }
    var function: String { "viz_" + key }
}

nonisolated enum SynthVisuals {
    static let all: [SynthVisual] = [
        SynthVisual(key: "nebula", name: "Nebula", blurb: "Feedback clouds blooming out of the waveform",
                    post: SynthPostStyle(bloom: 0.55, grain: 0.02, aberration: 0.25, vignette: 0.35)),
        SynthVisual(key: "magneto", name: "Magnetosphere", blurb: "120,000 particles orbiting charges that flip on the kick",
                    particles: .magneto, post: SynthPostStyle(bloom: 0.7, grain: 0.02, aberration: 0.2, vignette: 0.35)),
        SynthVisual(key: "ridges", name: "Ridgelines", blurb: "The last eight seconds of spectrum as stacked mountain lines",
                    post: SynthPostStyle(bloom: 0.35, grain: 0.03, aberration: 0.1, vignette: 0.3)),
        SynthVisual(key: "liquid", name: "Liquid", blurb: "Marbled ink stirred by the bass",
                    post: SynthPostStyle(bloom: 0.3, grain: 0.03, aberration: 0.15, vignette: 0.3)),
        SynthVisual(key: "tunnel", name: "Tunnel", blurb: "A light tunnel that travels one ring per beat",
                    post: SynthPostStyle(bloom: 0.6, grain: 0.02, aberration: 0.35, vignette: 0.4)),
        SynthVisual(key: "aurora", name: "Aurora", blurb: "Slow curtains of light",
                    post: SynthPostStyle(bloom: 0.55, grain: 0.03, aberration: 0.1, vignette: 0.25)),
        SynthVisual(key: "orb", name: "Orb", blurb: "A molten sphere the low end reshapes",
                    post: SynthPostStyle(bloom: 0.6, grain: 0.025, aberration: 0.2, vignette: 0.35)),
        SynthVisual(key: "flow", name: "Flow", blurb: "Particles combed through a drifting flow field",
                    particles: .flow, post: SynthPostStyle(bloom: 0.55, grain: 0.02, aberration: 0.15, vignette: 0.3)),
        SynthVisual(key: "spectrum", name: "Spectrum", blurb: "LED bars with falling peak caps and a mirror floor",
                    post: SynthPostStyle(bloom: 0.55, grain: 0.02, aberration: 0.15, vignette: 0.3)),
        SynthVisual(key: "radial", name: "Sunburst", blurb: "A circular spectrum that leaves rings behind",
                    post: SynthPostStyle(bloom: 0.6, grain: 0.02, aberration: 0.25, vignette: 0.35)),
        SynthVisual(key: "scope", name: "Scope", blurb: "Phosphor oscilloscope and Lissajous figure",
                    post: SynthPostStyle(bloom: 0.7, grain: 0.03, aberration: 0.2, vignette: 0.4, scanlines: 0.25)),
        SynthVisual(key: "kaleido", name: "Kaleidoscope", blurb: "A mirrored mandala fed back into itself",
                    post: SynthPostStyle(bloom: 0.5, grain: 0.02, aberration: 0.3, vignette: 0.4)),
        SynthVisual(key: "fireworks", name: "Fireworks", blurb: "A shell bursts on every kick",
                    particles: .fireworks, post: SynthPostStyle(bloom: 0.8, grain: 0.02, aberration: 0.15, vignette: 0.3)),
        SynthVisual(key: "terrain", name: "Terrain", blurb: "Flying over a landscape made of the spectrum",
                    post: SynthPostStyle(bloom: 0.45, grain: 0.03, aberration: 0.15, vignette: 0.35)),
        SynthVisual(key: "ripples", name: "Ripples", blurb: "Every beat drops a ring into still water",
                    post: SynthPostStyle(bloom: 0.4, grain: 0.025, aberration: 0.15, vignette: 0.3)),
        SynthVisual(key: "starfield", name: "Starfield", blurb: "Warp speed locked to the tempo",
                    post: SynthPostStyle(bloom: 0.65, grain: 0.02, aberration: 0.3, vignette: 0.3)),
        SynthVisual(key: "cells", name: "Stained Glass", blurb: "Cells that light as their frequencies sound",
                    post: SynthPostStyle(bloom: 0.45, grain: 0.03, aberration: 0.15, vignette: 0.3)),
        SynthVisual(key: "galaxy", name: "Galaxy", blurb: "A spiral disc that breathes with the bass",
                    particles: .galaxy, post: SynthPostStyle(bloom: 0.75, grain: 0.02, aberration: 0.15, vignette: 0.35)),
        SynthVisual(key: "dots", name: "Dot Matrix", blurb: "An LED wall where the spectrum ripples outward",
                    post: SynthPostStyle(bloom: 0.55, grain: 0.02, aberration: 0.15, vignette: 0.3)),
        SynthVisual(key: "silk", name: "Silk", blurb: "Soft folds of colour for quiet music",
                    post: SynthPostStyle(bloom: 0.3, grain: 0.035, aberration: 0.1, vignette: 0.25)),
    ]

    static func index(of key: String) -> Int? { all.firstIndex { $0.key == key } }
}
