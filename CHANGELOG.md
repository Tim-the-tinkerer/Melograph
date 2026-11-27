# Changelog

All notable changes to **Melograph** are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project aims to follow [Semantic Versioning](https://semver.org/).

## [1.7.0] - 2026-11-27

### Changed

- Transcription runs Basic Pitch on the TensorFlow.js WASM backend, with up to four workers at a time. Each worker is replaced after a batch so a long file does not keep growing the web process.

### Fixed

- Note decoding no longer stalls the last part of the progress bar. The model’s pitch-contour output is not copied or assembled, and notes are decoded from the flat frame and onset activations.
- Switching Strict, Balanced, or Sensitive re-decodes those saved activations instead of looking like a second transcription stuck near the end of the bar.
- A long transcription could make WebKit kill the page and leave the progress bar stuck. Workers are replaced after each batch. On this Mac a 6.4 minute clip finished in 93s, and the web process stayed under 1.9 GB. If the page is still killed, the app reports that it ran out of memory instead of waiting.

## [1.6.0] - 2026-11-24

### Added

- **Scale** and **Root** on a transcription. The scales match Glyphone: Chromatic, Major, Minor, Pentatonic, Blues, and Whole tone. Chromatic keeps the detected pitches. Any other scale snaps each note to the nearest scale tone, and a tie snaps down. Switching back to Chromatic restores the detection.
- The piano roll and keyboard dim the pitches outside the selected scale.
- A snapped export adds the scale to the suggested file name, such as `Song 3 Parts Unified C Major.mid`.

## [1.5.0] - 2026-10-03

### Added

- **Edit notes** after a transcription. Turn it on and click a note in the piano roll to leave it out of playback and the exported MIDI. ⌘Z puts a note back. Changing sensitivity detects the notes again.

## [1.4.2] - 2026-10-03

### Changed

- A Theremin track now also stores the instrument name Theremin, so another player can tell it from Ocarina.

## [1.4.1] - 2026-10-03

### Fixed

- Theremin stays on the written pitch. The tone is softer, notes no longer start flat, and chords no longer clip on the way through the reverb.

## [1.4.0] - 2026-10-03

### Added

- **Theremin** in the instrument menu. It plays in the app as its own voice. Exported MIDI uses Ocarina and adds `(Theremin)` to the track name, because General MIDI has no theremin patch.

### Changed

- The instrument menu groups General MIDI programs by family. Pad 1 sits with Pads 2–8. Favorites stay at the top.

## [1.3.1] - 2026-10-03

### Changed

- Suggested export names include the export mode. Transcription uses `Single Track` or `3 Parts Unified` / `3 Parts Separated`. XOR uses `Interference` or `With Sources`.

## [1.3.0] - 2026-10-03

### Added

- **XOR** mode. Choose two MIDI files and Melograph samples their note-velocity grids, XORs the cells, and plays the difference as a third voice.
- Matching velocities cancel. A note in only one file passes through. Two different velocities leave the bitwise difference, which is what makes the interference glitch.
- Grid sizes from 1/8 to 1/64, at Voice A’s opening tempo. Finer grids stutter more where the parts drift.
- Hear Voice A, Voice B, and the interference together or alone. The interference defaults to Lead 2 (sawtooth).
- Export the interference as one MIDI track, or export all three parts on separate tracks.
- File → XOR Two MIDI Files… (⇧⌘O). Dropping MIDI, or opening a `.mid` file, switches into XOR mode.

## [1.2.0] - 2026-08-29

### Added

- Open **video** files (MP4, MOV, M4V, and other AVFoundation movies). Melograph extracts the soundtrack, transcribes it to MIDI, and can play the picture with **Video**.
- Added explicit **Unified** and **Separated** styles for **3 Parts** playback and export.
- **Unified** keeps Bass, Harmony, and Melody on separate tracks/channels while using the selected instrument for all three.
- **Separated** uses Acoustic Bass for Bass, String Ensemble 1 for Harmony, and the selected instrument for Melody.
- Added an in-app recommendation for **Unified** on short clips (under 60 seconds) and Sensitive transcriptions, where role assignment is more likely to jump between tracks.

### Changed

- **Unified** is now the default 3-part style. This is more forgiving for short clips, speech-heavy audio, drones, and uncertain transcriptions while preserving editable track separation.
- The Instrument help text now explains how its behavior differs between Unified and Separated styles.

## [1.1.4] - 2026-08-28

### Fixed

- Restored role-specific instruments for **3 Parts** playback and export.
- Bass now uses Acoustic Bass (GM program 32), Harmony uses String Ensemble 1 (GM program 48), and Melody continues to use the instrument picker.
- Fixed format-1 exports incorrectly writing the selected Melody program to all three musical tracks.

## [1.1.3] - 2026-08-27

### Changed

- The Instrument picker now sets the timbre for every part, including Bass and Harmony in **3 Parts**. Choosing Pad 2 (Warm) (or any other GM program) again sounds like a single instrument across the transcription.
- 3 Parts still splits notes onto separate tracks/channels; it no longer forces Acoustic Bass and String Ensemble.

## [1.1.2] - 2026-08-27

### Changed

- Split the bottom bar into a transport row and an options row so Sensitivity, Export, and Instrument no longer wrap or clip.
- Sensitivity / Export / Instrument now use fixed captions with hidden picker labels, matching Glyphone.
- Header no longer repeats the note-count status once a transcription is on screen.

## [1.1.1] - 2026-08-27

### Changed

- Instrument picker now matches Glyphone: favorites first, then the full General MIDI set (128 programs).

## [1.1.0] - 2026-08-28

### Added

- Added **3 Parts** post-transcription separation into Bass, Harmony, and Melody.
- Added Standard MIDI File **format 1** multitrack export with a conductor track plus separate Bass, Harmony, and Melody tracks.
- Added musical register guardrails to the 3-part separator:
  - soft G3 Bass ceiling with continuity exceptions
  - adaptive handling of isolated extreme-high Melody detections
- Added true **3-part in-app playback**. Bass, Harmony, and Melody now play simultaneously on separate MIDI channels with Acoustic Bass, String Ensemble 1, and the selected Melody instrument.
- Changing the Export picker between **Single Track** and **3 Parts** now immediately changes the in-app MIDI audition without retranscribing the audio.

### Fixed

- Fixed a launch-time `Bundle.module` assertion in hand-assembled app bundles.
- Runtime resource lookup now uses the app's directly packaged `Contents/Resources` files and safe fallbacks.
- `build-app.sh` now asks SwiftPM for its architecture-specific release output path before copying the executable and generated resource bundle.
- Fixed the MIDI preview previously always playing the original single-track transcription even when **3 Parts** was selected.

### Changed

- **3 Parts** is the default MIDI export/playback mode; **Single Track** remains available for the original format-0 behavior.
- Version updated to **1.1.0 (build 2)**.

## [1.0.0] - 2026-08-27

### Added

- Initial macOS app: **audio-to-MIDI** transcription.
- Drag-and-drop, File → Open, and microphone recording.
- On-device Basic Pitch model (Spotify) for polyphonic note detection.
- Waveform, piano roll, and keyboard preview.
- Original audio vs MIDI playback through the macOS DLS synth.
- Sensitivity presets and General MIDI instrument picker.
- Standard MIDI file export.
- App icon, SwiftPM package, and `build-app.sh` release packaging.
