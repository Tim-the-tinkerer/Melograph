# Melograph

A native macOS **audio-to-MIDI** converter. Drop in a recording of a voice, guitar, piano, or almost any other instrument and get a Standard MIDI file you can play, inspect, and export to a DAW.

Transcription uses [Basic Pitch](https://github.com/spotify/basic-pitch), the lightweight polyphonic model from Spotify’s Audio Intelligence Lab. The model runs on-device in the app.

## Features

- Open **WAV, AIFF, MP3, M4A, AAC, CAF, FLAC** and **video** (MP4, MOV, M4V, and other movies AVFoundation can read)
- **Drag-and-drop** a file, **File → Open**, or **Record** from the microphone
- Polyphonic note detection (chords, overlapping notes)
- Live **waveform**, **piano roll**, and **keyboard**
- Play the original audio or the transcribed MIDI (macOS General MIDI synth), including simultaneous 3-part Bass/Harmony/Melody audition
- Sensitivity: Strict / Balanced / Sensitive
- Instrument picker with the same General MIDI set as Glyphone (favorites, then all 128 programs)
- Export either a single-track format-0 MIDI or a 3-part format-1 MIDI (`.mid`)

Works best on a **single instrument or vocal**. Mixed full-band recordings still produce notes, but they are a starting point, not a perfect score.

## Build & run

```bash
./build-app.sh
```

Creates and opens `Melograph.app`. Use `--no-launch` to build only.

```bash
swift build -c release   # binary only → .build/release/Melograph
```

Requires macOS 13+, Xcode command-line tools.

To rebuild the bundled transcription worker after changing `Scripts/worker-src.js`:

```bash
./Scripts/bundle-web.sh
```

## Usage

1. Launch Melograph.
2. Drop an audio or video file, click **Try a C major sample**, or click **Record** and sing / play.
3. Wait while notes are detected (progress is shown in the header).
4. Press **Play MIDI** (Space) or **Original** / **Video** to compare.
5. Tweak **Sensitivity** if you want more or fewer notes — re-decode is instant after the first pass.
6. **Export MIDI** (⌘S) and open the file in a DAW or in Pianola.

Keyboard: **Space** play/pause MIDI · **⌘O** open · **⌘S** export · **⌘R** record · **⌘.** stop.

## Tech

SwiftUI + AppKit shell. Audio is decoded and resampled to 22 050 Hz mono with `AVAudioFile` / `AVAudioConverter`. Video files are opened with `AVAssetReader`, which pulls the soundtrack (and shows a preview when a picture track is present). Note transcription runs Spotify Basic Pitch (TensorFlow.js) in a hidden `WKWebView`. MIDI is written locally as SMF format 0 (Single Track) or format 1 (3 Parts). Playback uses the macOS DLS General MIDI synth via `AVAudioEngine`; 3 Parts auditions Bass, Harmony, and Melody simultaneously on separate MIDI channels with either a Unified or Separated timbre style.

Basic Pitch is licensed under Apache 2.0. See [NOTICE](NOTICE).

### Multitrack export

The Export picker can write either the original single-track format-0 MIDI or a format-1 **3 Parts** file. The same picker also controls the in-app MIDI audition: **Single Track** plays every note on one channel, while **3 Parts** plays Bass, Harmony, and Melody simultaneously on separate MIDI channels. In 3 Parts, **Unified** (the default) uses the selected instrument for all three tracks, which is more forgiving for short clips, speech-heavy audio, drones, and uncertain transcriptions. **Separated** uses Acoustic Bass for Bass, String Ensemble 1 for Harmony, and the selected instrument for Melody, which is useful for longer material with stable musical roles. Melograph recommends Unified for clips under 60 seconds and for Sensitive-mode transcriptions, but does not force the choice. 3 Parts uses a conservative post-transcription heuristic to divide detected notes into **Bass**, **Harmony**, and **Melody** tracks. This does not rerun Basic Pitch and is not source separation; it is intended as an editable starting point for a DAW. The separator includes register guardrails: Bass normally stays at or below G3 unless a higher note clearly continues the bass line, and isolated extreme-high detections are moved to Harmony unless they have nearby melodic support or are strong sustained notes.
