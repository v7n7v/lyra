import Foundation
import CLyraWinAudio

// Kept out of main.swift: top-level code there is main-actor isolated, and the render callback runs on the
// WASAPI stream thread.

final class ToneState: @unchecked Sendable {
    var phase = 0.0
    let increment: Double
    let level: Float
    let silent: Bool
    init(frequency: Double, level: Float, silent: Bool) {
        increment = 2 * Double.pi * frequency / 48_000
        self.level = level
        self.silent = silent
    }
}

let renderTone: lyra_render_fn = { context, buffer, frames in
    guard let context, let buffer else { return }
    let state = Unmanaged<ToneState>.fromOpaque(context).takeUnretainedValue()
    for i in 0..<Int(frames) {
        let sample: Float = state.silent ? 0 : state.level * Float(sin(state.phase))
        state.phase += state.increment
        if state.phase > 2 * Double.pi { state.phase -= 2 * Double.pi }
        buffer[i * 2] = sample
        buffer[i * 2 + 1] = sample
    }
}
