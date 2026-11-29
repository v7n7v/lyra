// The Mac half of the audio code. The portable half (mixer, effects, players, analysis, transitions) is Core's
// `LyraDSPCore`; it is re-exported here, so `import LyraDSP` keeps giving the app the whole engine API.
//
// This module adds what only the Mac has:
// - `AVAudioEngineOutputHost` (the master and cue outputs) and `DualDeckAudioEngine.init()`,
// - `AVFoundationAudioFileDecoder` and `AVAudioFileRecordingWriter`, with the defaults that keep the old call sites,
// - the CoreAudio process taps (`DualDeckAudioEngine.attachProcessTap` and friends), `AudioDeviceManager`,
// - Google Cast.
@_exported import LyraDSPCore
