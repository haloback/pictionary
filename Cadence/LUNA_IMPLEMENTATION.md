# Cadence: complete design and implementation guide (for a LUNA version)

This document explains everything Cadence does and how it does it, so that it can be rebuilt or ported to run with Universal Audio's **LUNA**. It describes the code on branch `claude/piano-accompaniment-app-e3rqif` (folder `Cadence/`, about 7,300 lines of Swift, 35 engine tests), and ends with a concrete plan for the LUNA version.

Contents

1. [What Cadence is](#1-what-cadence-is)
2. [How someone uses it](#2-how-someone-uses-it)
3. [Architecture](#3-architecture)
4. [Data model](#4-data-model)
5. [Music theory layer](#5-music-theory-layer)
6. [Voicing engine](#6-voicing-engine)
7. [Progressions: generated, famous, reharmonized, imported](#7-progressions)
8. [The style library](#8-the-style-library)
9. [Patterns and the step-grid notation](#9-patterns-and-the-step-grid-notation)
10. [The arranger: turning a session into notes](#10-the-arranger)
11. [Feel: humanizer, swing and learned grooves](#11-feel)
12. [Song sections](#12-song-sections)
13. [The band that listens](#13-the-band-that-listens)
14. [Live playing: the performer](#14-live-playing-the-performer)
15. [Tempo detection, recording and quantize](#15-tempo-detection-recording-and-quantize)
16. [Real-time playback: the conductor](#16-real-time-playback-the-conductor)
17. [Sound, MIDI input and MIDI files](#17-sound-midi-input-and-midi-files)
18. [Persistence and undo](#18-persistence-and-undo)
19. [User interface](#19-user-interface)
20. [Implementing it for LUNA](#20-implementing-it-for-luna)
21. [Testing](#21-testing)
22. [Reference tables](#22-reference-tables)

---

## 1. What Cadence is

Cadence is an accompanist for people who want to sound good on a keyboard right away and get better over time. You pick a style, start playing, and a band plays with you. Whatever you play is corrected into the key: wrong notes slide to the nearest right note, mashed clusters become real chords, and your hands take on the technique of the instrument you pick (a violin plays one soft, connected line; a guitar strums chord shapes).

Core promises:

- **You can't play a wrong note.** Three correction strengths, plus key-mapping modes where white keys play only the scale or each key plays a whole chord.
- **It sounds human.** Swing, playing slightly behind the beat, timing drift, accents, phrase dynamics, fills and anticipated chord changes, all tuned per style.
- **Huge range of styles.** 64 hand-tuned genres × 8 moods × band sizes ≈ 1,300 styles.
- **Songs, not just loops.** Sections (verse, chorus, bridge…) with their own chords and energy, fills and build-ups between them.
- **The band listens.** It gets louder when you dig in, leaves space when you're busy, and answers your pauses with a fill.
- **Everything is MIDI.** Record takes as layers, then drag out a multi-track MIDI file (one track per layer, chord names as markers).
- **On-device.** No network; sound comes from built-in instruments.

## 2. How someone uses it

1. Open the app. A default style (Neo-Soul) is loaded with a generated four-chord progression in a suitable key.
2. Play anything on a MIDI keyboard (or the Mac keyboard). The band starts on the first note and follows your tempo.
3. Change the **style** (1,300 options, searchable, or browse the style map), the **key**, the **instrument your hands become**, and the **correction strength**.
4. Shape the chords: click a chord for reharmonization ideas, pick a famous progression, type chords, or drop in a MIDI file.
5. Press **Build a song** to get intro → verse → pre-chorus → chorus → … → outro, each with its own energy.
6. Press **Record**. After a one-bar count-in, your playing is captured. Stop, and the take becomes a new looping layer. Record more layers on top.
7. Mute, solo, extend or delete layers. Adjust each take's timing from "as played" to "on the grid".
8. Drag **MIDI out** into a DAW: every layer arrives as its own MIDI track.

## 3. Architecture

Cadence is a Swift package with two targets:

| Target | Platform | Role |
|---|---|---|
| `CadenceCore` | Any (macOS, Linux, iOS) | All music logic. No UI, no audio, no threads. Deterministic and unit-tested. |
| `Cadence` | macOS 14+ | SwiftUI app: audio engine, real-time scheduler, MIDI input, screens. |

The split is the most important design decision for the LUNA port: **`CadenceCore` can be reused unchanged**. Only the shell (audio, clock, UI) changes.

### File map

`Sources/CadenceCore/`

| File | What it contains |
|---|---|
| `Theory.swift` | `ScaleType` (12 scales), `Key`, note naming, diatonic chord building, nearest-scale-note snapping |
| `Chord.swift` | `ChordQuality` (30 qualities), `Chord`, symbol parsing, Roman numerals, coloring; `ChordSlot`, `Progression` |
| `Voicing.swift` | `VoicingStyle` (8 styles) and the voice-leading `VoicingEngine` |
| `Instrument.swift` | `InstrumentID` (43), `InstrumentProfile` (articulation, range, velocity, strum…), GM `Drum` notes |
| `Patterns.swift` | Step-grid parser, `DrumGroove` (31), `CompStyle` (28), `BassStyle` (20), `LineStyle` (4) |
| `Style.swift` | `PartSpec`, `Feel` presets, `HarmonyProfile`, `Style`, and `StyleLibrary` (builds ~1,300 styles) |
| `ProgressionGenerator.swift` | Writes a four-chord loop for a style and key; picks a suitable key |
| `Reharmonizer.swift` | Chord substitution ideas with reasons; `NamedProgression` library (25) |
| `KeyMap.swift` | Key-mapping modes (any key / white = scale / one-key chords) and `KeyMapper` |
| `Session.swift` | `NoteEvent`, `SnapStrength`, `Track`, `Session` (the whole document) and backwards-compatible decoding |
| `Song.swift` | `SongSection`, `SectionKind`, `BarHarmony`, section helpers and song building |
| `Arranger.swift` | Renders any track for any bar into `NoteEvent`s |
| `Humanizer.swift` | Swing, timing, velocity, articulation, groove application |
| `Groove.swift` | `GrooveTemplate` (learned feel), `BandResponse`, `ResponseTracker`, phrase variations, build-ups |
| `Performer.swift` | Live note interpretation (snap, mash, mono, strum, key maps), `TempoDetector`, `TakeRecorder`, `Quantizer` |
| `MIDIFile.swift` | Standard MIDI File writer/reader; `Exporter` (multi-track export) |
| `ChordDetector.swift` | Chord and key detection from MIDI notes; text chord parsing |
| `Random.swift` | Seeded RNG (SplitMix64) and a stable string hash |

`Sources/Cadence/`

| File | What it contains |
|---|---|
| `CadenceApp.swift` | App entry point, menus and keyboard shortcuts |
| `AppModel.swift` | Observable app state; every edit, undo/redo, import/export, session files |
| `Audio/AudioEngine.swift` | AVAudioEngine with one sampler per layer, shared reverb |
| `Audio/Conductor.swift` | Real-time scheduler thread, transport, count-in, click, live input path |
| `Audio/MIDIInput.swift` | CoreMIDI input (all sources, hot-plug, sustain pedal) |
| `Views/*.swift` | Stage, Studio, style browser, sections bar, options popover, theme |

### Data flow

```
 MIDI keyboard ──► MIDIInput ──► Conductor.liveNoteOn ──► Performer (snap/mash/strum)
                                     │                        │
                                     │                        ├──► AudioEngine (live sampler)
                                     │                        └──► TakeRecorder (when recording)
                                     ├──► ResponseTracker (band listens)
                                     └──► TempoDetector (auto tempo)

 Session ──► Arranger.render(track, bar, response) ──► NoteEvents ──► Conductor queue ──► AudioEngine samplers
    ▲
    └── AppModel.mutate (every UI edit, with undo)
```

## 4. Data model

Everything a user makes is one `Session` value (a struct, `Codable`, `Hashable`). Copying it is cheap; the real-time side gets an immutable snapshot.

### Session

| Field | Type | Meaning |
|---|---|---|
| `styleID` | String | Style in `StyleLibrary` |
| `key` | `Key` | Tonic (0–11) + scale |
| `progression` | `Progression` | The main chord loop |
| `tempo` | Double | BPM |
| `autoTempo` | Bool | Follow the player's tempo |
| `snap` | `SnapStrength` | strict / guided / free |
| `keyMap` | `KeyMap` | anyKey / whiteKeysScale / chordKeys |
| `liveInstrument` | `InstrumentID` | What your hands sound like |
| `tracks` | [`Track`] | Band layers and recorded takes |
| `variationSeed` | Int | Re-rolls the band's random choices |
| `minimumBars` | Int | Song length floor (set by recording) |
| `progressionSource` | String | "Generated", "Typed", "Edited", a file name or a famous progression |
| `sections` | [`SongSection`] | Song form; empty = loop the main progression |
| `sectionProgressions` | [String: `Progression`] | Chords for sections that have their own |
| `bandFollowsMe` | Bool | Band reacts to your playing |
| `countInBars` | Int | 0–2 bars of click before recording from a stop |
| `clickEnabled` | Bool | Metronome while playing |
| `takeQuantize` | Double | Default timing correction for new takes (0–1) |
| `quantizeGrid` | Int | Steps per beat: 2 = 8ths, 3 = triplets, 4 = 16ths |
| `groove` | `GrooveTemplate?` | Learned feel applied to the band |

Derived values:

- `songBars` = (sections ? total section bars : progression bars), raised to `minimumBars` and to the end of any dragged region or recorded take.
- `isAudible(track)`: not muted, and if any track is soloed, only soloed tracks.

### Track

| Field | Meaning |
|---|---|
| `id`, `name`, `colorIndex` | Identity and display |
| `source` | `.generated(PartSpec)` (a band member) or `.recorded` (your take) |
| `instrument` | `InstrumentID` |
| `muted`, `solo`, `volume` | Mixer |
| `startBar`, `lengthBars?` | Region; nil length = runs to the end of the song |
| `take`, `takeBars` | Recorded notes (beats from take start, as played) and loop length |
| `humanize` | 0 robotic … 1 style default … 2 very loose |
| `quantize`, `quantizeGrid` | Non-destructive timing correction applied on playback |

### PartSpec (a band member)

`kind` (`.comp(CompStyle)`, `.bass(BassStyle)`, `.drums(DrumGroove)`, `.line(LineStyle)`), `instrument`, optional `voicing`, `density` (0–1, how much it plays), `volume`.

### NoteEvent

`pitch` (MIDI 0–127), `velocity` (1–127), `start` and `duration` in **beats**. All musical time in the engine is in beats; seconds appear only at the audio boundary.

### Backwards compatibility

`Session` and `Track` have hand-written `init(from:)` that use `decodeIfPresent` with defaults for every field added after the first version, so old saved sessions keep loading. Keep this pattern for every future field.

## 5. Music theory layer

### Scales (`ScaleType`)

Major, natural minor, Dorian, Phrygian, Lydian, Mixolydian, Locrian, harmonic minor, melodic minor, major pentatonic, minor pentatonic, blues. Each has `intervals`. Pentatonic and blues scales use a **harmonic parent** (major, natural minor, Mixolydian) for building chords.

### Key

- `contains(pitch)`, `degree(of:)`, `pitchClasses`.
- `prefersFlats`: computed from the relative major tonic (F, B♭, E♭, A♭, D♭, G♭ are flat keys), so note names are spelled correctly (E♭ not D♯ in F Dorian).
- `nearestScaleNote(to:direction:)`: if the pitch is in the scale, keep it; otherwise search ±1, ±2… semitones. `direction` breaks ties: moving up the keyboard rounds up, moving down rounds down. This makes runs feel natural.
- `diatonicChord(degree:seventh:)`: stacks thirds within the scale and classifies the result (maj7, 7, m7, mMaj7, m7♭5, °7, aug, triads).

### Chords

- `ChordQuality` (30): triads, sus, power, 6ths, add9, sevenths, 9ths, 11ths, 13ths, maj7♯11, 7♭9, 7♯9, 7♭13. Each has `intervals` (extensions above the octave), a display `suffix`, `isMinor`, `isDominant`, `triadFamily`.
- `Chord`: `root`, `quality`, optional slash `bass`. Helpers for third, fifth, seventh and extensions.
- **Parsing** (`Chord.parse`): root letter + accidentals (`#`, `♯`, `b`, `♭`), then the longest matching alias from a table (`maj7`, `M7`, `Δ`, `m7b5`, `ø`, `dim7`, `°`, `7sus`, `add9`…), then an optional `/bass`. Unknown suffixes fall back to the longest known prefix.
- **Roman numerals** (`roman(in:)`): degree relative to the major scale (♭VI etc.), lowercase for minor family; in minor keys, diatonic flat degrees are written plainly. Examples: Fm9 in F Dorian = `i9`, A♭maj7 in C major = `♭VImaj7`.
- **Coloring** (`colored(level:)`): upgrades a basic chord to the style's richness. Level 0 triads, 1 sevenths, 2 ninths, 3 rich (11ths, 13ths, ♯11, altered dominants).

### Progression

An ordered list of `ChordSlot(chord, beats)` that loops. Key methods, all taking a beat position that may exceed one loop:

- `slotIndex(atBeat:)`, `chord(atBeat:)`
- `slotEnd(atBeat:)`: absolute beat where the current chord ends
- `nextChord(afterBeat:)`

## 6. Voicing engine

`VoicingEngine` decides which actual keys play a chord and moves smoothly from chord to chord.

### Styles

| Style | Shape | Typical use |
|---|---|---|
| triad | root–3rd–5th, any inversion | pop, folk, rock |
| close | four notes within an octave; 9th replaces root, 11th/13th replaces 5th | gospel, soul, ballads |
| drop2 | close voicing with the 2nd-from-top dropped an octave | jazz, gospel |
| rootless | jazz "A" (3–5/13–7–9) and "B" (7–9–3–5/13) forms | jazz, neo-soul |
| shell | root–7–3 or root–3–7 | bebop, blues left hand |
| quartal | stacked 4ths from the 3rd or 7th, each bent to the nearest chord tone or 9th | modal jazz, neo-soul, cinematic |
| spread | root–5–3(+8va)–7–extension, wide | ballads, cinematic, pads |
| guitar | E-shape and A-shape barre chords (6/5 strings), root ≤ A3 | all guitar parts |

### Algorithm

1. **Candidates.** Rotatable styles: for each inversion and each octave that fits the range, stack the pitch classes upward. Fixed styles (shell, spread, guitar): place the interval template on every root octave that fits.
2. **Cost** of each candidate:
   - distance of its centre from the middle of the range (weighted more when there is no previous chord);
   - mud penalty: intervals of ≤ 3 semitones below E3, or < 5th below A2;
   - voice-leading: for each new note, the distance to the nearest previous note, plus half the reverse;
   - top-voice smoothness: 0.6 × the jump in the top note.
3. Pick the cheapest. `voiceLoop` runs over the loop twice so the last chord leads smoothly back into the first.

Ranges per style (intersected with the instrument's range): triad 55–79, close 53–79, drop2 48–79, rootless 50–77, shell 41–67, quartal 50–81, spread 38–84, guitar 40–76, melodic lines 48–84.

## 7. Progressions

### Generated (`ProgressionGenerator`)

Each style has a `HarmonyProfile`: a list of four-chord templates written as scale degrees (0 = tonic), a color level, and an "all dominant" flag (blues). Generation:

1. Seeded pick of a template (the first template weighted ×2).
2. Build diatonic chords for each degree in the session key (sevenths if color ≥ 1).
3. Blues: every chord becomes a dominant 7th.
4. Color each chord to the style's level.
5. Color ≥ 2: 20% chance the third chord becomes a secondary dominant of the fourth.
6. Color 0: 25% chance the last chord becomes sus4 for motion.
7. Each chord lasts one bar.

Template families (degrees): pop `[0,4,5,3]` (I–V–vi–IV) and variants; rock (Mixolydian ♭VII); jazz ii–V–I and I–vi–ii–V; soul (Dorian vamps); neo-soul descents (IV–iii–ii–I); gospel (IV–V–iii–vi); minor pop (i–VI–III–VII); cinematic; classical cadences; blues; Latin; Afro; ambient; country; reggae; lo-fi; bossa; funk; modal.

`suggestedKey`: guitar-friendly keys for rock/folk/blues (G, D, A, E, C), flat keys for jazz/gospel/soul (F, B♭, E♭, A♭, D♭, C), otherwise common keys.

### Famous progressions (`NamedProgression`, 25)

Written as semitone offsets from the tonic + quality (+ optional beats), so they drop into any key; minor ones switch the key to minor. Grouped by mood: Pop (Axis, Sad Pop, Doo-Wop, Pachelbel-style, Royal Road), Rock (Mixolydian Rock), Cinematic (Epic Minor, Andalusian Cadence, Minor Plagal Lift, Lydian Float), Jazz (ii–V–I, Rhythm Changes A, Minor ii–V–i, Backdoor), Soul (Neo-Soul Descent, a IVmaj7–III7–vi7–v7–I7 turn, Dorian Vamp), Gospel (1–4 vamp, Walk-up with ♯iv°7), Blues (Twelve-Bar), Latin (Bossa Turnaround), African, Caribbean, Classical (cadence, minor lament).

### Reharmonizer

For a chord and the chord after it, returns suggestions with a reason and a kind:

| Kind | What it suggests |
|---|---|
| Add color | Same root, richer quality (maj9, 6, add9, maj7♯11; m9, m11; 9, 13, 7sus4, 7♯9, 7♭9, 7♭13) |
| Same function | Diatonic chords sharing ≥ 2 notes (vi for I, ii for IV); first inversion over the 3rd; tritone sub for dominants |
| Borrowed | The chord on the same degree in parallel minor, major, Dorian, Mixolydian, Lydian, Phrygian, harmonic minor |
| Lead into next chord | V7 of next, ♭II7 of next, passing diminished a half step below, sus dominant of next |

In the UI, "lead into" suggestions **split** the current chord in half and insert the approach chord in the second half.

### Imported and typed

- **Typed:** `"Dm9 G13 | Cmaj9 | A7b13"`: bars split by `|` (chords in a bar share its beats); without bars, one chord per bar. The key is inferred.
- **MIDI file:** see [Chord detection](#chord-and-key-detection). A drum-only MIDI file is treated as a **groove** instead of chords.

## 8. The style library

A `Style` combines: name, family, summary, tempo range and default, meter (`beatsPerBar` and `stepsPerBeat`: 4 = 16th grid, 3 = triplet/12-8 grid), a `Feel`, a `HarmonyProfile`, a default scale, a list of `PartSpec`s (the band), the default live instrument and voicing, and style-map coordinates (`energy`, `acousticness`, both 0–1).

### Generation

`StyleLibrary.build()` multiplies:

- **64 base genres** (table in [§22](#22-reference-tables)), each hand-tuned,
- × **8 variations**:

| Variation | Tempo | Energy | Density | Feel looseness | Color |
|---|---|---|---|---|---|
| Classic | ×1 | 0 | 0 | ×1 | +0 |
| Late Night | ×0.88 | −0.2 | −0.2 | ×1.2 | +1 |
| Uptempo | ×1.15 | +0.2 | +0.1 | ×0.9 | +0 |
| Sparse | ×0.95 | −0.25 | −0.35 | ×1 | +0 |
| Live Band | ×1 | +0.05 | +0.05 | ×1.5 (+4 ms behind) | +0 |
| Lo-fi Tape | ×0.92 | −0.15 | −0.1 | ×1.8 (+10 ms behind, swing ≥ 0.3) | +1 |
| Cinematic | ×0.94 | −0.05 | −0.1 | ×1.1 (adds a string pad) | +1 |
| Unplugged | ×0.96 | −0.1 | −0.05 | ×1.2 (electric → acoustic instruments) | +0 |

- × **band sizes**: Band (all parts), Trio (first three), Duo (first two), skipped when identical to a bigger one.

Result: about **1,300 styles**, each with a unique id like `neo-soul-late-night-trio`.

Search matches words in name, family, summary, variation and band size, plus synonyms ("rainy" → late night/lo-fi/ballad/bossa, "church" → gospel/hymn/worship, "movie" → cinematic/film, "90s", "70s", "chill", "happy", "sad", "dance").

### Feel presets

| Preset | Swing | Swing unit | Jitter (ms) | Behind (ms) | Velocity variance | Dynamics |
|---|---|---|---|---|---|---|
| straight | 0 | 8th | 6 | 0 | 0.08 | 0.75 |
| tight | 0 | 16th | 2.5 | 0 | 0.05 | 0.80 |
| pocket | 0.45 | 16th | 9 | 16 | 0.13 | 0.70 |
| swing8 | 0.62 | 8th | 9 | 6 | 0.12 | 0.70 |
| shuffle | 1.0 | 8th | 8 | 4 | 0.10 | 0.75 |
| laidBack | 0.25 | 16th | 10 | 12 | 0.12 | 0.68 |
| lilt | 0.18 | 16th | 7 | 4 | 0.10 | 0.72 |
| rubato | 0 | 8th | 16 | 0 | 0.15 | 0.62 |

## 9. Patterns and the step-grid notation

Every rhythm is a one-bar text grid. The grid's length sets the resolution: 16 characters = 16ths in 4/4; 12 = triplets in 12/8 or 16ths in 3/4.

| Char | Meaning |
|---|---|
| `X` | accent (velocity 1.0) |
| `x` | normal (0.78) |
| `o` | soft (0.58) |
| `g` | ghost (0.34, dropped first at low density) |
| `-` | hold the previous hit one more step |
| `.` | rest |
| `1`–`9` | arpeggio step (n-th note of the voicing, wrapping up an octave) |
| `R` / `r` | bass root / ghost root |
| `F`, `O`, `T` | bass fifth, octave, third |
| `A` | bass approach note into the next chord |
| `W` | walking bass note |

Each line pairs a **target** with a grid. Examples:

```
Pop drums:        kick  "X.....x.X......."
                  snare "....X.......X..."
                  hat   "x.o.x.o.x.o.x.o."
Neo-soul comp:    chord "X-----g..x--..g."   low "..........o....."
Bossa comp:       upper "x-.x-.x-..x-.x-."   low "X.......X......."
Alberti:          arp   "1-3-2-3-1-3-2-3-"
Walking bass:           "W---W---W---W---"
Tumbao bass:            "......R-....F---"
```

Pattern families (full list in [§22](#22-reference-tables)):

- **DrumGroove (31)**, each with a one-bar **fill** variant (jazz/brush, four-on-the-floor, trap and tom-fill families).
- **CompStyle (28)**: sustained, half notes, quarter/8th pulses, pushed 8ths, reggae skank, neo-soul, gospel stabs, Charleston, bossa, montuno, arpeggios, Alberti, ballad arpeggio, 8th/16th strums, Travis picking, highlife picking, house stabs, lo-fi, funk chops, stride, reggaeton, amapiano, horn stabs, waltz, 12/8 arpeggio.
- **BassStyle (20)**: whole root, root–fifth, rock 8ths, pop, walking, bossa, octaves, one-drop, afro, 808 slide, tumbao, funk, Motown, DnB sub, reggaeton, gospel, log drum, waltz, 12/8.
- **LineStyle (4)**: top voice (melody following the top of each chord with passing tones), counter-melody (short scale runs answering between chords), pad, drone.

## 10. The arranger

`Arranger(session:)` precomputes voicings for every progression (main + each section's) and every voicing setup used by the band. Then `render(track:bar:response:)` returns that track's notes for one bar. Rendering is **deterministic**: the RNG is seeded from (track id, bar, variation seed), so a bar sounds the same every time round until you press "Vary the band".

Per bar:

1. **Region check.** Skip if the bar is outside the track's region.
2. **Recorded take:** loop the take every `takeBars`, apply the track's quantize pull, done.
3. **Where are we in the song** (`session.harmony(atBar:)` → `BarHarmony`): which progression, the bar inside its section (`localBar`), section energy, whether this is the first or last bar of a section, the next section's energy.
4. **Density** = part density × (0.45 + 0.75 × section energy) × band-response busyness, clamped 0.08–1.
5. **Pattern** for the part, then **phrase variation** (see §11).
6. **Keep or drop each hit:** downbeats always; ghost notes with probability density × 0.9; others 0.55 + density × 0.6.
7. **Resolve pitches** against the chord at that moment:
   - **Anticipation:** an off-beat hit within half a beat of a chord change that rings across it plays the **next** chord (how real players push changes).
   - Comp: whole voicing, upper notes, lowest note, or arpeggio step; capped to the instrument's voice count; held no longer than the chord. Strummed instruments roll the notes (down on beats, up on off-beats) with the instrument's strum spread and an accent curve. The top note is slightly louder than inner voices.
   - Bass: root placed near E2 (range E1–G3), fifth/octave/third relative to it, approach = a semitone (or tone) around the next chord's bass note, walking = root on chord starts, an approach on the last beat before a change, chord tones and scale steps between. Slash chords use their bass note.
   - Lines: pads hold the voicing for the chord's length; drones hold root + fifth; top-voice lines sing the top note with a passing tone into the next chord; counter-melodies run 3–5 scale steps into the next chord's top note.
   - Drums: section-end fills or build-ups, response fills, crash on section downbeats or when you lift the band (see §12–13).
8. **Humanize** (§11), with velocity scaled by (0.78 + 0.3 × section energy) × your loudness.
9. Shift from section-local time to song time.

## 11. Feel

### Humanizer

For each note, given the style's `Feel`, the track's humanize amount, the tempo and an optional groove:

- **Placement:** a learned groove's offset for that 16th if present, otherwise **swing** (8th swing moves the "and" later by up to a triplet: +swing/6 beat; 16th swing moves the "e" and "a" by +swing/12).
- **Timing:** + behind-the-beat (ms → beats; halved for a drum downbeat) + Gaussian jitter (×0.6 on beats). Never earlier than 15 ms before the bar.
- **Velocity:** pattern velocity × beat accent (1.08 on beat 1, 1.03 on beat 3 in 4/4, 0.95 on 8ths, 0.9 on 16ths) × phrase swell (peaks mid-phrase, +7%) × style dynamics × instrument velocity scale × section/response scale × groove accent, + Gaussian variance; clamped 8…instrument ceiling.
- **Length:** × instrument length scale; staccato shortened, legato overlapped by 40 ms, sustain held, others ×0.94; ±4% random. Drums fixed at 0.12 beats.

### Phrase variations (`GrooveVariation`)

Over every four bars (counted from the section start): bar 1 plain, bar 2 a light variation, bar 3 plain, bar 4 a turnaround.

- Drums: ghost-snare pickups on free off-beat 16ths (1 in bar 2, 2 in bar 4); bar 4 turns the last closed hat into an open hat and may add a kick on the last 16th.
- Comp: bar 2 may anticipate a hit by an 8th; bar 4 may drop the last hit and adds a push on the last 8th.
- Bass: bar 4 replaces the last beat with fifth → approach; bar 2 may add an octave pop.
- Plus the style's own fills on phrase ends (75% at density > 0.35).

### Learned grooves (`GrooveTemplate`)

Learned from any notes (a dropped MIDI drum loop or one of your takes, minimum 8 notes):

1. For each note, find its nearest 16th step in the bar and its offset from it (ignoring notes more than half a step away).
2. Per step: average offset (clamped ±0.12 beat) and average velocity ÷ overall mean (clamped 0.6–1.4).
3. Steps with no notes borrow from steps in the same position of other beats.

Applied by the humanizer to every band part, scaled by an amount control (0–1). This lets the whole band adopt a real drummer's or your own push and pull.

## 12. Song sections

`SongSection`: name, `SectionKind`, bars, intensity (0–1), and `chordsKey` (nil = main progression; otherwise a key into `sectionProgressions`, so **all choruses share one set of chords** and editing one edits all).

| Kind | Default bars | Default energy | Own chords |
|---|---|---|---|
| Intro | 4 | 0.35 | no |
| Verse | 8 | 0.6 | no |
| Pre-Chorus | 4 | 0.75 | yes (last chord becomes the dominant or 7sus4) |
| Chorus | 8 | 1.0 | yes |
| Bridge | 8 | 0.7 | yes |
| Breakdown | 4 | 0.25 | no |
| Outro | 4 | 0.4 | no |

- **Build a song** creates intro, verse, pre-chorus, chorus, verse, pre-chorus, chorus, bridge, chorus, outro.
- Contrasting chords: generated with offset seeds until different from the verse; fallback rotates the verse's chords.
- Each section's progression restarts at the section's first bar.
- Drums: the last bar of a section is a **fill**, or a **build-up** (snare 8ths then 16ths, rising velocity, plus kicks) when the next section is ≥ 0.2 more energetic and the groove is an energetic one. A crash lands on the first bar of any section with energy ≥ 0.55.
- Section editing: length, energy (whisper/low/medium/high/full), own chords or main chords, duplicate, move, delete. The chord strip edits the selected section's chords.

## 13. The band that listens

`ResponseTracker` collects your note-ons (time and velocity, last 6 s). Once per bar, just before the band plays it, it produces a `BandResponse`:

| Output | Rule |
|---|---|
| loudness | target = mean velocity of the last 3 s ÷ 85, clamped 0.72–1.25 (1.0 when silent); smoothed 55/45 with the previous bar |
| lift | loudness > 1.12 → crash on phrase starts |
| busyness | > 6 notes/s → 0.65; > 3.5 notes/s → 0.85; else 1.0 |
| fill | you played, then stopped for ≥ 2 beats (and < 8 s): one drum fill, busyness ≥ 1.05; not repeated until you play again |

The arranger multiplies density by busyness and velocities by loudness. Turn it off with "Band follows me".

## 14. Live playing: the performer

`Performer` turns key presses into the notes that sound. It is not thread-safe; the conductor serializes access.

### Correction (`SnapStrength`)

- **Free:** pitch as played.
- **Strict:** nearest tone of the current chord.
- **Guided (default):** nearest scale note; but if this key is part of a mash, or lands on a strong beat (first 12% or last 7% of a beat), use the nearest chord tone when it is within 2 semitones.
- Ties follow your direction of travel (moving up rounds up).

### Mashes

Keys pressed within **40 ms** of each other form a group. Every key after the first is treated as a mash and pulled to chord tones, so a fistful of keys becomes a voiced chord. Duplicate output pitches are reference-counted: they sound once and stop when the last key that produced them is released.

### Instrument technique

- **Monophonic** instruments (violin, cello, flute, sax, bass…): only one note sounds. Within a mash only the highest note wins. A new note replaces the old one; legato instruments release the old note 30 ms after the new one starts.
- **Strummed** instruments (guitars, harp): once a mash reaches 3 keys, play a real chord shape (guitar voicing near the mash, voice-led) with the strum spread between strings; further keys in that mash are ignored.
- **Voice limits:** extra notes beyond the instrument's maximum are dropped.
- **Velocity:** × instrument scale, capped at its ceiling (a violin never gets harsh).

### Key maps (`KeyMapper`)

- **Any key:** correction as above.
- **White = scale:** white keys walk the scale from the tonic at middle C, in any key or mode (pentatonic scales keep rising across octaves). Black keys play the current chord's tones: C♯ root, D♯ 3rd, F♯ 5th, G♯ 7th, A♯ the colour tone. These notes are already right, so only Strict corrects them further.
- **One-key chords:** white keys C–B play the key's chords I–vii (coloured to the style); black keys play the progression's chords in order. Voiced around the key you pressed and voice-led from the last one; strummed on guitars; top note only on solo instruments; keys below C3 add the bass note underneath.

### Sustain pedal

While held, releases are deferred; on pedal-up every deferred key is released (and recorded at that time).

## 15. Tempo detection, recording and quantize

### Auto tempo (`TempoDetector`)

- Onsets closer than 60 ms are merged (a chord is one onset); the last 8 s are kept.
- Needs ≥ 6 onsets and ≥ 5 intervals (pairs up to 4 s apart).
- For every BPM in the style's range (0.5 BPM steps), each interval scores how close it is to a whole number of beats, half-beats or double-beats (Gaussian, σ 0.06; weights 1.0, 0.55, 0.7). A prior near the current tempo adds up to 20%.
- Accept if the mean score > 0.35. The conductor moves halfway toward the estimate, at most every 1.5 s, only when the change is ≥ 1.5 BPM and not while recording.

### Recording (`TakeRecorder`)

- From a stop: the transport starts at −count-in beats (click only), recording starts at bar 1.
- While playing: recording starts at the current bar; looping is turned off so the song runs forward as long as you play.
- Note-on/off pairs are collected in song beats (strum delays included). On stop, held notes are closed, the length is rounded up to whole bars, and the take becomes a track at the front of the list. Its region runs to the end of the song, looping every `takeBars`.
- Takes are stored **as played**. `Quantizer.pull(beat, grid, amount)` moves a note `amount` of the way to the nearest grid line on playback, so timing can be tightened or loosened later. New takes start at the session's default amount (0.3) and grid.

## 16. Real-time playback: the conductor

The conductor owns the clock and a scheduler thread (`userInteractive` QoS).

- **Clock:** absolute beat = anchor beat + (now − anchor time) × tempo / 60. Tempo changes re-anchor at the current position. Absolute beats count up forever.
- **Song position:** (absolute − offset), wrapped to the song length when looping. Negative = counting in.
- **Scheduling:** the thread renders each bar about one beat ahead, converts events to (absolute beat, track, pitch, velocity/0 for off), and keeps a queue sorted by beat (offs before ons at the same time). It fires due events, then sleeps until the next event or 2 ms.
- **Edits while playing:** queued note-ons that haven't started are dropped and the current bar is re-rendered from now; queued note-offs are kept so nothing hangs. Tracks that become inaudible get all-notes-off.
- **Band response:** computed once per bar at scheduling time.
- **Click:** wood block (GM 76 on the downbeat, 77 on other beats), always during count-in, otherwise when enabled.
- **Live input path** (MIDI thread): lock → start the transport if stopped (the band starts on your first note) → song position and chord there → `ResponseTracker` → `Performer` → recorder → tempo detection → unlock → send notes to the live sampler immediately (delayed ones via a timer) → post a UI update to the main thread.

## 17. Sound, MIDI input and MIDI files

### Audio engine (macOS app)

AVAudioEngine; one `AVAudioUnitSampler` per layer, plus a live sampler and a click sampler. Samplers load the **General MIDI bank built into macOS** (`gs_instruments.dls`) using each instrument's GM program; drum kits use the percussion bank with the kit program (standard, brush 40, jazz 32, electronic 24, 808 25). All samplers feed a mixer → medium-hall reverb (16% wet) → output. Note-ons and offs are reference-counted per pitch so overlapping notes re-strike instead of cutting each other off.

### MIDI input

CoreMIDI client with a MIDI 1.0 input port connected to every source; reconnects on setup changes (hot-plug). Parses note-on/off and CC 64 (sustain). The Mac keyboard also plays: `A W S E D F T G Y H U J K O L P ; '` from C, `Z`/`X` octave down/up.

### MIDI file writer

Standard MIDI File format 1, 480 PPQ. Track 0: title, tempo, time signature, and **chord names as marker events** at each chord change. One track per audible layer: name, volume (CC 7), program change, notes (offs before ons at the same tick). Drums on channel 10; other layers on channels 1–16 skipping 10. A single layer can be exported on its own.

### MIDI file reader

Format 0/1, running status, meta events (tempo, time signature, track name), SysEx skipped, note-on velocity 0 = off.

### Chord and key detection

- Split the file into half-bar windows (whole bars in odd meters), up to 16 bars.
- Per window: a 12-bin pitch-class profile weighted by overlap × (velocity + 0.3), and the lowest sustained note as the bass.
- Score each root × 14 candidate qualities: notes inside − 0.9 × notes outside − penalties for missing root/3rd (0.35) or other tones (0.15) − a small complexity cost; +0.12 if the bass is the root. Add a slash bass if it's a chord tone.
- Fill rests with the previous chord, merge repeats, round the loop to whole bars.
- Key: Krumhansl–Schmuckler correlation against major and minor profiles.

## 18. Persistence and undo

- **Autosave:** the session is saved as JSON to Application Support one second after the last edit, and restored at launch.
- **Session files:** Save / Save As / Open `.cadence` (pretty JSON of `Session`). Dropping a `.cadence` file on the window opens it.
- **Undo/redo:** every edit goes through `AppModel.mutate(label, change)`, which stores the previous whole `Session` (up to 100 steps). Edits with the same label within 0.8 s (slider drags) are coalesced into one step. Tempo changes from auto-tempo are not undo steps.

## 19. User interface

Two views share a header.

**Header:** app name and session title, undo/redo, style button (opens the browser), key and scale menu, tempo (BPM, auto on/off, stepper), snap strength, MIDI device status, Stage/Studio switch, and the **Drag MIDI out** chip (click to save instead).

**Stage (default, for playing):**

- Sections bar (or **Build a song** when looping).
- Progression card: a ring showing the loop with the current chord large (name, Roman numeral, the voicing your hands would play), a playhead dot, and chord cards below. Each chord card has a menu of reharmonization ideas grouped by kind, lead-ins, any chord in the key, length, insert and remove. Buttons: famous progressions, type chords, import .mid, reharmonize.
- "What you played → what we heard": recent key presses as hollow circles and the notes that sounded as filled circles, on scale rows, with a count of corrected notes.
- "Your hands become": eight quick instruments plus the full list, the instrument's description, and the key-map picker.
- Layer bar: record button (pulses while recording), options popover (count-in, click, take timing and grid, band follows me, groove), status (count-in / bar x of y), play/stop, layer pills (click mute; right-click solo, edit, delete; drag out one layer), add layer.

**Studio (for arranging):**

- Chord lane with sections bar and chord strip.
- Timeline: section ruler, bar ruler, one lane per layer (colour bar, name, role, M/S buttons) with a mini piano-roll region; drag the region's right edge to change its length; right-click for preset lengths. Zoom buttons; red playhead.
- Inspector: instrument (all 43), volume; for takes, timing (as played → grid), grid, "teach the band this take's feel"; for band parts, humanize, busyness, pattern, voicing; mute/solo/delete; snap strength; key map; your instrument.
- Keyboard (3 octaves): scale keys lit, chord tones tinted, keys you pressed outlined, notes that sounded filled; labels change with the key map (note names, chord names); clickable.

**Style browser:** search with synonyms, family chips, a style map (energy × acousticness; drag across it to audition-select), a list with tempo ranges, the selected style's summary and band, and a "keep my chords" toggle.

**Shortcuts:** ⌘N new, ⌘O open, ⌘S save, ⇧⌘S save as, ⌘I import chords, ⌘E export, ⌘Z/⇧⌘Z undo/redo, ⌘↩ play/stop, ⌘R record, ⌘L styles, ⌘G new progression, ⇧⌘G vary band, ⌘B build song, ⌘K click; with the window focused, space plays and R records.

---

## 20. Implementing it for LUNA

> Check these assumptions against Universal Audio's current LUNA documentation before committing to an approach: which plugin formats LUNA hosts on your platform, whether it accepts **MIDI output** from plugins, and whether it supports **multi-output** instruments. The plan below has a route that works without either.

### What changes and what doesn't

| Part | In the LUNA version |
|---|---|
| `CadenceCore` (theory, styles, arranger, performer, MIDI files…) | **Reuse unchanged.** It has no UI, audio or threading dependencies. |
| Clock and transport (`Conductor`) | **Replace.** LUNA owns tempo, position, play and record. Follow the host. |
| Audio engine | **Replace** with the plugin's render callback (or MIDI output to LUNA instruments). |
| MIDI input | **Replace** with MIDI arriving on the plugin's track. |
| Recording | **Mostly LUNA's job.** LUNA records the track; Cadence can still keep takes as layers. |
| Auto tempo | **Change** to a suggestion: a plugin can't set the host tempo. |
| UI | **Adapt** the SwiftUI views into the plugin window; drop transport controls. |
| Session files / autosave | **Replace** with plugin state saved inside the LUNA session. |

### Three ways to run Cadence with LUNA

**Route A: Audio Unit instrument plugin (recommended).** Cadence becomes an instrument on a LUNA instrument track. It receives your keyboard's MIDI from the track, plays the corrected notes and the band, and renders audio itself.

- Simplest for the player: insert, pick a style, play.
- Works even if LUNA ignores MIDI output from plugins.
- If LUNA supports multi-output instruments, give each layer its own output bus so it can be mixed on separate LUNA channels; otherwise mix internally.

**Route B: MIDI generator feeding LUNA's instruments.** The plugin outputs MIDI (your corrected notes and each band layer) to other LUNA instrument tracks (UA instruments, Spitfire, etc.). This gives the best sounds and real LUNA MIDI tracks to edit, but **requires LUNA to support MIDI output from plugins**. Check this first.

**Route C: standalone app + virtual MIDI ports (works today with any DAW).** Keep the Mac app and add CoreMIDI **virtual sources**, one per layer ("Cadence – You", "Cadence – Bass", …). In LUNA, set each MIDI track's input to one of those ports and record. Add host sync by following MIDI clock / song position from LUNA, or just let Cadence lead and record its output. This is the least work: about a day on top of the current app. The existing drag-and-drop MIDI export already lands in LUNA as multi-track MIDI.

A sensible order: build **Route C** first (quick, proves the workflow), then **Route A**, adding Route B's MIDI output if LUNA supports it.

### Route A in detail: an Audio Unit (v3) instrument in Swift

Structure:

```
CadenceLuna/
  CadenceLunaApp/            # container Mac app (required to ship an AUv3); can host the same UI standalone
  CadenceLunaExtension/      # the Audio Unit app extension
    CadenceAudioUnit.swift   # AUAudioUnit subclass: busses, parameters, state, render block
    RenderEngine.swift       # real-time safe event player + voice/sampler bridge
    BarPrefetcher.swift      # background thread that renders bars ahead with CadenceCore
    PluginViewController.swift  # AUViewController hosting SwiftUI
  Shared/                    # SwiftUI views adapted from Sources/Cadence/Views
  Package: CadenceCore       # as a local Swift package dependency, unchanged
```

Component type: `aumu` (music device / instrument), with a MIDI input; set `MIDIOutputNames` if adding Route B.

**1. Host sync, replacing the Conductor's clock.** Each render call:

- Read `musicalContextBlock` (current tempo, time signature, `currentBeatPosition`, sample offset to next beat) and `transportStateBlock` (playing, recording, moving, current sample position).
- Song beat = host beat position (LUNA's bar 1 = song beat 0, or let the user set an offset).
- Transport starts and stops follow LUNA. Count-in and click are LUNA's; drop Cadence's.
- Loop with LUNA's cycle range if it reports one; otherwise loop the song as Cadence does.
- Auto-tempo: keep `TempoDetector`, but show "You're playing at ~96 BPM. Set the project tempo?" instead of changing tempo.

**2. Real-time safety (the main engineering work).** The render thread must not allocate, lock, call into Swift ARC-heavy code, or do I/O. `CadenceCore` allocates (arrays, structs), so it must not run on the render thread.

- **Prefetch on a background thread.** `BarPrefetcher` renders bars ahead of the playhead (2–4 bars) with `Arranger.render(track:bar:response:)` and pushes plain event structs (`sampleTime`, `layer`, `pitch`, `velocity`) into a **lock-free single-producer/single-consumer ring buffer**. The render block only reads from it. When the session changes or the host jumps (`transportStateBlock` reports moving, or the beat position is discontinuous), bump a generation counter and re-render from the new position; the render thread drops events from old generations and sends all-notes-off.
- **Band response** is computed by the prefetcher from a second ring buffer of live note-ons written by the render thread (timestamp + velocity).
- **Live notes.** MIDI from the host arrives in the render block's event list. The `Performer` must answer immediately with minimal latency, but it allocates. Options: (a) run `Performer` on a high-priority worker and accept one buffer of extra latency (about 3–6 ms at 128–256 samples), or (b) port the snapping/mash logic to a small allocation-free struct with fixed-size arrays for the render thread (snapping is just table lookups against the current chord's pitch-class set and the key's scale, which the prefetcher publishes atomically per bar). Option (b) is recommended for the "can't play a wrong note" feel.
- **Recording takes inside the plugin** (optional, since LUNA records the track): the render thread logs corrected note events to a ring buffer; a worker assembles `TakeRecorder` takes.

**3. Sound.** AUv3 instruments can't host other instruments, so the plugin needs its own voices:

- Simplest: embed `AVAudioUnitSampler` instances in a private `AVAudioEngine` running in **manual rendering mode**, pulled from the render block (one per layer, GM bank as now). Verify CPU and that the sampler is real-time safe enough in manual mode.
- Better: a small built-in sample player (SFZ or SoundFont) per layer with your own sample sets; this also addresses "better sounds".
- Multi-out: one output bus per layer (if LUNA supports it) or a stereo mix plus a separate "You" bus.

**4. Parameters (automatable in LUNA).** Expose an `AUParameterTree`:

| Parameter | Values |
|---|---|
| Snap strength | Strict / Guided / Free |
| Key map | Any key / White = scale / One-key chords |
| Band follows me | on/off |
| Band volume, your volume | dB |
| Section energy override | 0–1 (automate builds in LUNA) |
| Section select | index (automate the song form from LUNA's timeline) |
| Humanize, busyness | 0–2 / 0–1, global multipliers |
| Groove amount | 0–1 |
| Per-layer mute | on/off ×8 |

Style, key, chords, sections and instruments are document state, not parameters.

**5. State.** Override `fullState` (and `fullStateForDocument`) to store the `Session` as JSON data under a key like `"cadence.session"`, plus a format version. LUNA saves it with the session; restoring decodes it (the existing tolerant decoder keeps old states loading). Use factory presets for the 64 base styles if you want them in LUNA's preset browser.

**6. UI.** `AUViewController` hosting the SwiftUI views (`NSHostingView`). Reuse the Stage view (sections bar, progression ring, chord strip, snap display, instrument picker, layer pills) and the style browser. Remove: play/stop, record, count-in, click, tempo stepper (LUNA's), session files and the Mac-keyboard piano (the plugin window doesn't get key focus reliably in a DAW). Keep the drag-out MIDI chip: dragging a `.mid` from the plugin window onto LUNA's timeline is a fast way to commit the band to real MIDI tracks; confirm LUNA accepts drags from plugin windows.

**7. Windows.** If you need LUNA on Windows, the Swift engine doesn't port directly. Port `CadenceCore` to C++ (it is about 3,000 lines of straightforward value-type code; the tests in §21 make a good port checklist) and build the plugin with JUCE (VST3/AU from one codebase). JUCE gives host sync (`AudioPlayHead`), MIDI in/out, state, and multi-bus outputs.

### Suggested build plan

| Phase | Deliverable | Effort (one developer) |
|---|---|---|
| 1 | Route C: virtual MIDI ports per layer + follow LUNA's MIDI clock | 1–2 days |
| 2 | AUv3 skeleton: container app, extension, MIDI in, host tempo/position, state save | 2–3 days |
| 3 | Prefetcher + lock-free event ring + GM sampler voices; band plays in sync with LUNA | 3–5 days |
| 4 | Real-time performer (allocation-free snapping), latency tuning | 2–4 days |
| 5 | Plugin UI from existing SwiftUI views; parameters; presets | 3–5 days |
| 6 | Multi-out / MIDI out (if LUNA supports them); better sample sets | 3–10 days |
| 7 | Testing in LUNA: transport jumps, loops, tempo changes, offline bounce, session recall | 2–3 days |

### LUNA test checklist

- Insert on an instrument track; play: corrected notes sound with no audible extra latency at 128 samples.
- Play/stop/locate/loop in LUNA: the band follows, with no hanging notes after jumps.
- Change project tempo mid-song: the band follows on the next bar.
- Bounce/export offline: identical to real-time (the engine is deterministic per bar; check prefetching keeps up when the host renders faster than real time).
- Save, close, reopen the LUNA session: style, chords, sections and settings restore.
- Automate section energy and section select from LUNA's timeline.
- Two instances on two tracks with different styles.
- CPU at 64 samples with a full band.

---

## 21. Testing

`swift test` in `Cadence/` (macOS or Linux) runs 35 engine tests. They are also the best specification for a port:

- **Theory:** scale snapping with direction, diatonic chord qualities, chord parsing (including ♭/♯, slash chords, aliases), Roman numerals.
- **Voicing:** every style stays in range and spells the chord; rootless voice-leading moves less than 14 semitones in total per change.
- **Styles:** more than 1,000 unique styles; every base style renders sane notes for 4 bars (pitch 0–127, velocity 1–127, positive durations); rendering is deterministic; generated chords fit the key; mute/solo; dragging a region extends the song.
- **Performer:** guided snapping keeps every note in the scale; strict lands on chord tones; mashes produce chord tones with no duplicates and release cleanly; violin is monophonic and soft; guitar strums a mash with delays; tempo detection finds 96 BPM within 2; the take recorder rounds to whole bars.
- **MIDI:** write/read round trip (tempo, meter, notes, names); chord detection of Dm7–G7–Cmaj7–A7 from a file; typed progressions with bars; export has one track per layer plus drums on channel 10.
- **Key maps:** white keys rise monotonically through any scale and start on the tonic at middle C; black keys are chord tones; one-key chords map C = I, D = ii, C♯ = first progression chord; low keys add the bass.
- **Reharmonizer:** tritone sub, 13th colour, borrowed iv, V7/vi, ii-for-IV; famous progressions build in any key, blues has 12 bars, Epic Minor switches to minor.
- **Sections:** song form, shared chorus chords different from the verse, section start/end flags, breakdowns play fewer notes than choruses, editing one section's own chords leaves others alone, old saved sessions still decode.
- **Groove and response:** learned late off-beats shift notes late and soften them; loud/busy playing raises loudness and lowers busyness; a pause triggers exactly one fill; soft playing lowers loudness; bar 4 bass differs from bar 1; quantize pull on 16ths and triplets, applied to takes on playback.

CI: `.github/workflows/cadence.yml` builds, tests and packages `Cadence.app` on a macOS runner on every push that touches `Cadence/`.

---

## 22. Reference tables

### Base genres (64)

| Family | Genres (id · default BPM) |
|---|---|
| Pop | Modern Pop (modern-pop · 110), Piano Ballad (piano-ballad · 68), Synth Pop (synth-pop · 118), K-Pop Bright (k-pop · 122) |
| Rock | Pop Punk (165), Arena Rock (116), Classic Rock (124), Soft Rock 70s (92) |
| Soul & R&B | Motown (122), Classic Soul (84), Neo-Soul (80, default style), Modern R&B (76), Quiet Storm (68), Funk (106), Disco (120) |
| Gospel | Sunday Gospel (84), Gospel Shout (136), Worship Ballad (72), Spiritual Hymn (70) |
| Jazz | Swing Trio (150), Jazz Ballad (64), Bebop (220), Modal Jazz (136), Cool Jazz (120), Jazz Waltz (144, 3/4), Lounge (100), Smooth Jazz (94), Jazz Fusion (116) |
| Blues | Chicago Blues (84, 12/8), Slow Blues (60, 12/8), Boogie Woogie (160) |
| Folk & Country | Indie Folk (96), Singer-Songwriter (88), Country (112), Bluegrass (130), Americana (90), Celtic Jig (110, 12/8) |
| Latin | Bossa Nova (130), Samba (102), Salsa (96), Latin Pop (98), Reggaeton (94), Tango (120) |
| Caribbean | Roots Reggae (74), Dancehall (98), Steel Drum Calypso (110) |
| African | Afrobeats (104), Amapiano (112), Highlife Guitar Band (112), Afro-Cuban 6/8 (108, 12/8) |
| Electronic | Deep House (122), Drum & Bass (172), Synthwave (100) |
| Hip-Hop | Lo-fi Hip-Hop (80), Boom Bap (90), Trap Soul (140) |
| Ambient & Cinematic | Ambient (70), Cinematic Epic (96), Tender Film Score (70) |
| Classical | Classical Piano (84), Baroque Strings (104), Romantic Waltz (150, 3/4), Music Box Lullaby (68), Orchestral March (116) |

Each base defines its band. Example (Neo-Soul): Rhodes playing `neoSoulComp` with rootless voicings; electric bass `pop`; drum kit `neoSoul`; string pad at density 0.4; feel `pocket`; harmony neo-soul templates at colour 3; live instrument Rhodes.

### Instruments (43)

| Family | Instruments (GM program, articulation) |
|---|---|
| Keys | Grand Piano (0, normal), Felt Piano (0, sustain, soft), Rhodes (4, rootless voicing), Wurlitzer (4), Organ (16, sustain), Clavinet (7, staccato) |
| Guitar | Nylon (24, strum 14 ms), Acoustic (25, strum 11 ms), Clean Electric (27, strum 9 ms), Muted (28, staccato), Overdrive (29, strum, 3 voices) |
| Strings | Violin (40, legato, mono, soft), Viola (41), Cello (42), String Section (48, sustain), Pizzicato (45), Harp (46, strum 40 ms) |
| Winds & Brass | Flute (73), Clarinet (71), Tenor Sax (66), Trumpet (56) (all legato, mono), Horn Section (61, staccato stabs), Brass Ensemble (61, sustain) |
| Voices & Synths | Choir (52), Synth Pad (89), Warm Pad (89, quartal), Synth Lead (81, mono), Synth Pluck (84, staccato) |
| Bass | Upright (32), Electric (33), Slap (36), Synth (38), 808 (38, legato) (all mono) |
| Mallets | Marimba (12), Vibraphone (11, rootless), Kalimba (108), Steel Drums (114) |
| Drums | Drum Kit (0), Brush Kit (40), Jazz Kit (32), Electronic (24), 808 Kit (25), Percussion (0) |

Each profile also sets range, maximum voices, velocity scale and ceiling, length scale, and the voicing used for live mashes.

### Drum grooves (31)

none, pop, rock, four-on-the-floor, disco, half-time, boom bap, trap, lo-fi, jazz swing, brushes, bossa, samba, one drop, afrobeats, amapiano, highlife, gospel, funk, Motown, neo-soul, drum & bass, reggaeton, salsa, country, cinematic, ambient pulse, march, shuffle (12/8), six-eight (12/8), waltz (3/4).

### GM drum notes used

Kick 36, side stick 37, snare 38, clap 39, low/mid/high tom 45/47/50, closed/pedal/open hat 42/44/46, crash 49, ride 51, ride bell 53, tambourine 54, cowbell 56, bongos 60/61, congas 62/64, timbale 65, cabasa 69, shaker 70, clave 75, wood blocks 76/77 (click).
