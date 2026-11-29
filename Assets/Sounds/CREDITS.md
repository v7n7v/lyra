# Sound pad sounds

Every sound in this folder was **synthesized by Scripts/SoundForge, part of Lyra, GPL-3.0**. They are generated
offline from oscillators, FM, filtered noise, envelopes and small reverbs/echoes with a seeded random
generator, so nothing here is sampled, downloaded or derived from anyone else's recordings, and the files are
reproducible byte for byte.

Re-create them with `Scripts/generate_sounds.sh` (writes this folder, `catalog.json` and this file, then
runs the analysis pass: peak, loudness, DC offset, duration and loop-point checks).

Format: 48 kHz, stereo, 16-bit PCM WAV (TPDF dither at the final quantisation). Peaks at most -1 dBFS, about -12 LUFS (loudest 400 ms), 2 ms fades.
Holdable sounds carry `loopStart` / `loopEnd` in `catalog.json`: zero crossings over a steady section, with a
short crossfade baked in so looping while a pad is held is seamless.
