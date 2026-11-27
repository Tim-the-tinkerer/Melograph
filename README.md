# Melograph

A native macOS **audio-to-MIDI** converter. Drop in a recording of a voice, guitar, piano, or almost any other instrument and get a Standard MIDI file you can play, inspect, and export to a DAW.

Transcription uses [Basic Pitch](https://github.com/spotify/basic-pitch), the lightweight polyphonic model from Spotify’s Audio Intelligence Lab. The model runs on-device in the app.

## Features

- Open **WAV, AIFF, MP3, M4A, AAC, CAF, FLAC** and **video** (MP4, MOV, M4V, and other movies AVFoundation can read)
- **Drag-and-drop** a file, **File → Open**, or **Record** from the microphone
- Polyphonic note detection (chords, overlapping notes), spread across the CPU cores
- Live **waveform**, **piano roll**, and **keyboard**
- Play the original audio or the transcribed MIDI (macOS General MIDI synth), including simultaneous 3-part Bass/Harmony/Melody audition
- Sensitivity: Strict / Balanced / Sensitive
- **Scale** and **Root**, matching Glyphone: Chromatic, Major, Minor, Pentatonic, Blues, and Whole tone. Chromatic keeps the detected pitches. Any other scale snaps each note to the nearest scale tone, and a tie snaps down. The piano roll and keyboard dim the pitches outside the scale. Switching back to Chromatic restores the detection
- **Edit notes** after a transcription: click notes out of the piano roll. Playback and export keep what’s left. ⌘Z puts a note back
- Instrument picker for the General MIDI set, grouped by family, plus a Theremin. Favorites stay at the top, and Pad 1 sits with the other pads. Theremin plays in the app; a MIDI file stores it as Ocarina, adds `(Theremin)` to the track name, and writes the instrument name Theremin
- Export either a single-track format-0 MIDI or a 3-part format-1 MIDI (`.mid`)
- **XOR** two MIDI files into an interference sequence: their note-velocity grids are combined bitwise, and the difference plays as a glitchy third voice

Works best on a **single instrument or vocal**. Mixed full-band recordings still produce notes, but they are a starting point, not a perfect score.

## Build & run

```bash
./build-app.sh
```

Creates and opens `Melograph.app`. Use `--no-launch` to build only.

```bash
swift build -c release   # binary only → .build/release/Melograph
```

Requires macOS 13+, Xcode command-line tools. The build runs the XOR, scale, and transcription self-tests.

To rebuild the bundled transcription worker after changing `Scripts/worker-src.js`, `Scripts/infer-worker-src.js`, or `Scripts/decode-notes.mjs`:

```bash
./Scripts/bundle-web.sh
```

## Usage

1. Launch Melograph.
2. Drop an audio or video file, click **Try a C major sample**, or click **Record** and sing / play.
3. Wait while notes are detected (progress is shown in the header).
4. Press **Play MIDI** (Space) or **Original** / **Video** to compare.
5. Tweak **Sensitivity** if you want more or fewer notes — re-decode is instant after the first pass.
6. Choose a **Scale** and **Root** if you want the pitches pulled onto major, minor, pentatonic, blues, or whole tone. **Chromatic** puts the detected pitches back.
7. **Export MIDI** (⌘S) and open the file in a DAW or in Pianola. A snapped file’s suggested name includes the scale.

Keyboard: **Space** play/pause MIDI · **⌘O** open · **⇧⌘O** XOR two MIDI files · **⌘S** export · **⌘R** record · **⌘.** stop.

## XOR interference

Switch to **XOR**, or choose File → XOR Two MIDI Files…. Give Melograph two Standard MIDI files. It lines them up from the first tick and samples both onto one grid (1/8, 1/16, 1/32, or 1/64) at Voice A’s opening tempo.

Each cell stores the velocity sounding there, from 0 to 127. The cells are combined with a bitwise XOR:

- The same velocity in both files becomes silence.
- A note in only one file keeps its velocity.
- Two different velocities leave the leftover bits. That residual is the glitchy part of the third voice.

Dim bars in the piano roll are the sources. Bright bars are the interference. **Hear** can play Voice A and Voice B under it. Export writes the interference alone, or a format-1 file with all three tracks. The suggested file name ends with the export mode, `Interference` or `With Sources`. The grid follows Voice A’s tempo, so two files that start on the same downbeat interfere in time. A finer grid keeps more of their rhythmic disagreement.

## Tech

SwiftUI + AppKit shell. Audio is decoded and resampled to 22 050 Hz mono with `AVAudioFile` / `AVAudioConverter`. Video files are opened with `AVAssetReader`, which pulls the soundtrack (and shows a preview when a picture track is present). Note transcription runs Spotify Basic Pitch (TensorFlow.js, WASM) in a hidden `WKWebView`. The audio is split into the model’s windows. Up to four workers run at once, and each worker is replaced after a batch so a long file does not exhaust the web process. MIDI is written locally as SMF format 0 (Single Track) or format 1 (3 Parts). Playback uses the macOS DLS General MIDI synth via `AVAudioEngine`, plus an in-app Theremin. 3 Parts auditions Bass, Harmony, and Melody simultaneously on separate MIDI channels with either a Unified or Separated timbre style.

Basic Pitch is licensed under Apache 2.0. See [NOTICE](NOTICE).

### Multitrack export

The Export picker can write either the original single-track format-0 MIDI or a format-1 **3 Parts** file. The same picker also controls the in-app MIDI audition: **Single Track** plays every note on one channel, while **3 Parts** plays Bass, Harmony, and Melody simultaneously on separate MIDI channels. In 3 Parts, **Unified** (the default) uses the selected instrument for all three tracks, which is more forgiving for short clips, speech-heavy audio, drones, and uncertain transcriptions. **Separated** uses Acoustic Bass for Bass, String Ensemble 1 for Harmony, and the selected instrument for Melody, which is useful for longer material with stable musical roles. Melograph recommends Unified for clips under 60 seconds and for Sensitive-mode transcriptions, but does not force the choice. 3 Parts uses a conservative post-transcription heuristic to divide detected notes into **Bass**, **Harmony**, and **Melody** tracks. This does not rerun Basic Pitch and is not source separation; it is intended as an editable starting point for a DAW. The separator includes register guardrails: Bass normally stays at or below G3 unless a higher note clearly continues the bass line, and isolated extreme-high detections are moved to Harmony unless they have nearby melodic support or are strong sustained notes.
