# Sideman: complete specification

This document describes Sideman completely enough to rebuild it on another platform. It covers what the app does, its data model, every algorithm that writes the music, the MIDI it produces, the interface, and the reference data (genres, instrument types, recipes, presets) as appendices generated from the code.

The reference implementation is in this repository under `sideman/` (TypeScript, React, Electron). File paths below are relative to `sideman/`. Where this document and the code disagree, the code is the authority; please report the discrepancy.

## Contents

1. What Sideman does
2. Architecture
3. Conventions: time, randomness, determinism
4. Data model
5. Chord charts
6. Music theory layer
7. Performance layer: feel, humanising, clean-up
8. The generation pipeline
9. Instrument generators (drums, recorded drummer, percussion, bass, guitar, keys, horns, melodic lines)
10. The phrase bank and the band plan
11. Instrument types and their habits
12. Genres
13. Smart randomize, re-rolls, phrase swaps, takes and band presets
14. MIDI output
15. Reading chords from a MIDI file
16. Playback
17. User interface
18. Persistence and files
19. Desktop shell
20. Third-party material
21. Implementing Sideman in Luna
22. Recommended additions for the next version
23. Acceptance checks
24. Appendices A to I: reference tables

---

## 1. What Sideman does

Sideman turns a chord progression into a band of realistic, expressive MIDI parts.

The user's loop:

1. Type a chord chart such as `Dm9 | G13 | Cmaj9 | A7#9`, or pick a starter progression, or drop a MIDI file to read its chords.
2. Choose one of 28 genres, or a ready-made band preset (Appendix D).
3. Listen. The band plays with sampled General MIDI instruments.
4. Press Randomize to re-deal every unlocked player. Lock the parts you like. Per player, draw a different recipe or a new take of the same recipe; for phrase-bank parts, swap the phrase in a single bar.
5. Adjust each player's instrument type (for example breathy tenor, lead trumpet, fretless bass), feel (complexity, dynamics, humanise, expression, octave) and MIDI mapping (which controllers carry dynamics and vibrato, keyswitches, channel, program).
6. Drag a part or the whole band into a DAW, save MIDI files, or send playback live to any MIDI port.

What makes a part sound played rather than programmed:

- Every note has a humanised position and velocity, shaped by metric position and by the instrument (two-handed hi-hat accents, strum order across guitar strings, rolled piano chords, tongued horn attacks).
- Wind and string parts carry continuous controllers: a dynamics curve per note (swells, forte-piano, hairpins, natural decay), delayed vibrato on held notes, pitch bends for scoops, falls, doits, shakes, slides and glissandi.
- Articulations are tagged per note (staccato, marcato, legato, muted, dead note, slide, fall, doit, shake, glissando, growl, subtone, bend, slap, pop) and can be sent as keyswitches.
- Parts listen to each other: the bass locks to the drummer's kick; comping players take turns on a shared accent figure; horn sections are voiced under one lead line and breathe together; a lead and an answer trade bars instead of talking over each other.
- Drums can be real recordings: 2,640 bars of grooves and 646 fills played by session drummers (Groove MIDI Dataset, CC BY 4.0), re-fitted to the project's tempo and swing.

Scale of the library: 117 part recipes, 11,320 combinable phrase-bank phrases, 3,286 recorded drum bars, 28 genres, 11 instruments in 50 types, 28 band presets.

---

## 2. Architecture

```
            +--------------------------------------------------------------+
  UI        |  Toolbar · Song bar · Track lanes · Inspector · Popovers     |  src/ui/*
            +---------------------------+----------------------------------+
                                        | actions (zustand store)          src/ui/store.ts
            +---------------------------v----------------------------------+
  Engine    |  Project --generate()--> Arrangement (one Part per track)    |  src/engine/arrange.ts
  (pure)    |    chart.ts  theory.ts  perf.ts  phrasebank.ts               |
            |    drums.ts  livedrums.ts  bass.ts  guitar.ts  fretboard.ts  |
            |    keys.ts  voicing.ts  horns.ts  lines.ts  library.ts       |
            |    midi.ts (profiles, SMF write/read)  detect.ts             |
            +---------------------------+----------------------------------+
                                        |
            +---------------------------v---------------+  +---------------+
  Output    |  Player: scheduler, sampled GM synth,     |  | MIDI files,   |
            |  sketch synth, Web MIDI out               |  | native drag   |
            +-------------------------------------------+  +---------------+
              src/audio/*                                    electron/*, src/platform.ts
```

Design rules that the rest of this document depends on:

- **The engine is pure and deterministic.** `generate(project)` is a function of the project only. Every random choice comes from a seeded generator derived from seeds stored in the project. The same project always yields the same notes, which is what makes takes, undo and saved sessions reproducible. The engine has no UI, DOM or audio dependencies (one `atob`/`Buffer` fallback in `livedrums.ts`).
- **Regenerate everything on every change.** The app does not edit notes incrementally. Any project change (chart, tempo, a slider, a recipe) produces a new project object, and the whole arrangement is regenerated. Generation of a full band takes a few milliseconds to tens of milliseconds.
- **Abstract performance, concrete MIDI later.** Parts store notes plus abstract controller curves (`dyn`, `vib`, `ped` in 0..1) and pitch bends in semitones. A per-track MIDI profile maps those onto real controllers only at output time, so one performance can drive any synth.
- **Musical knowledge lives in recipes.** A recipe (`PatternDef`) is a generator for one instrument family. Recipes are data plus small generator functions; the randomiser chooses among them.

---

## 3. Conventions: time, randomness, determinism

### Time

| Constant | Value | Meaning |
| --- | --- | --- |
| `PPQ` | 480 | ticks per quarter note |
| `BEAT` | 480 | one beat |
| `BAR` | 1920 | one 4/4 bar |
| `S16` | 120 | one sixteenth-note step |

All positions are ticks from the start of the arrangement. Only 4/4 is supported. Many generators work on a grid of 16 steps per bar; step weights are 3 (downbeat), 2 (beat), 1 (eighth), 0 (sixteenth). The phrase length is 4 bars: fills, breaths, cadences and crashes happen at phrase ends (`(bar + 1) % 4 == 0`, or the last bar).

Milliseconds convert to ticks with `ticks = ms * tempo * PPQ / 60000`.

### Random numbers

All randomness uses this 32-bit generator. A port must reproduce it exactly (unsigned 32-bit arithmetic, `imul` = 32-bit integer multiply) if takes saved in one implementation are to sound the same in another.

```ts
class RNG {
  seed: uint32; s: uint32            // seed = input >>> 0, or 0x9e3779b9 if zero
  f(): number {                      // float in [0, 1)
    let t = (this.s += 0x6d2b79f5);
    t = imul(t ^ (t >>> 15), t | 1);
    t ^= t + imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  }
  int(lo, hi)        = lo + floor(f() * (hi - lo + 1))
  range(lo, hi)      = lo + f() * (hi - lo)
  chance(p)          = f() < p
  pick(arr)          = arr[floor(f() * arr.length)]
  weighted(items, w) // roulette selection; non-positive weights count as zero; all zero -> items[0]
  gauss()            = (f() + f() + f() + f() - 2) * 1.732    // approx. normal, sd 1
  shuffle(arr)       // Fisher-Yates from the end
  fork(label)        = new RNG((imul(seed, 2654435761) ^ hashStr(String(label))) >>> 0)
}
hashStr(s) = FNV-1a 32-bit: h = 2166136261; for each UTF-16 code unit c: h ^= c; h = imul(h, 16777619); return h >>> 0
```

`fork` derives an independent stream from the generator's original seed (not its current state), so adding a random call in one place never changes the results of another fork. Generators fork liberally by purpose (`'bass'`, `'bar' + n`, `'swap3:2'`), which keeps changes local.

New seeds for user actions come from `Math.random()` (`newSeed()`), so pressing Randomize twice gives different bands, but every resulting state is reproducible from the project.

---

## 4. Data model

TypeScript notation. Optional fields are marked `?`.

### Performance data

```ts
type Art = 'sustain' | 'staccato' | 'marcato' | 'legato' | 'mute' | 'ghost' | 'slide' | 'fall'
         | 'slap' | 'pop' | 'doit' | 'shake' | 'gliss' | 'growl' | 'subtone' | 'bend';

interface Note { t: number; d: number; p: number; v: number; art?: Art }  // ticks, ticks, MIDI pitch, velocity 1..127
interface Ctrl { t: number; k: 'dyn' | 'vib' | 'ped'; v: number }       // abstract controller, 0..1
interface Bend { t: number; s: number }                                   // pitch bend in semitones (fractional)
interface PhraseUse { bar: number; id: string; name: string }             // which bank phrase a bar uses
interface Part { notes: Note[]; ctrl: Ctrl[]; bends: Bend[]; phrases?: PhraseUse[] }
```

`dyn` is the breath or bow pressure curve (mapped to CC11/CC1/CC2/CC7), `vib` is vibrato depth, `ped` is the sustain pedal (0 up, 1 down). Notes without `art` are plain sustained notes.

### Harmony

```ts
interface Chord {
  sym: string;                       // as typed, normalised
  root: number; bass: number;        // pitch classes 0..11 (bass differs for slash chords)
  third: 3 | 4 | null; fifth: 6 | 7 | 8 | null; seventh: 9 | 10 | 11 | null;
  sixth: boolean; sus: 2 | 5 | null;
  tensions: number[];                // semitones above root mod 12: 1 b9, 2 9, 3 #9, 5 11, 6 #11, 8 b13, 9 13
  quality: 'maj' | 'min' | 'dom' | 'dim' | 'hdim' | 'aug' | 'sus' | 'power';
  nc?: boolean;                      // "N.C.", no chord: pitched players rest
}
interface Key { tonic: number; minor: boolean }
interface ChordSpan { t: number; d: number; chord: Chord; bar: number; change: boolean }
```

`change` is true when the span starts a different chord symbol from the previous span (the first span is always a change). Generators use it to decide where to force roots, re-voice chords and lift the pedal.

### Players and project

```ts
type InstId = 'drums' | 'perc' | 'bass' | 'guitar' | 'keys' | 'trumpet' | 'alto' | 'tenor' | 'trombone' | 'bari' | 'flute';
type Family = 'drums' | 'bass' | 'guitar' | 'keys' | 'horn';           // plus 'perc' as its own lane
type StyleId = 'funk' | 'soul' | 'pop' | 'rock' | 'jazz' | 'bossa' | 'reggae' | 'ballad' | 'neosoul' | 'afrobeat' | 'blues';
                                                                        // the 11 feel families

interface TrackParams {               // per-player "Feel"
  complexity: number;  // 0..1, default 0.5: busyness, fills, ghost notes, variation
  dynamics: number;    // 0..1, default 0.7: velocity scale and dynamics-curve level
  humanize: number;    // 0..1, default 0.5: timing and velocity looseness
  expression: number;  // 0..1, default 0.6: frequency of slides, scoops, falls, vibrato, graces
  octave: number;      // -1, 0, 1 (stored range -2..2)
}

interface Traits {                    // instrument-type habits, 1 = normal, 0 = never
  scoop; fall; doit; shake; gliss; vib; growl; subtone; slide; ghost; bend; grace: number;
}

interface Track {
  id: string;
  inst: InstId;
  variant: string;          // instrument type id (Appendix B)
  patternId: string;        // recipe id (Appendix C)
  seed: number;             // this player's take
  plan: number;             // seed of the band plan this player follows (shared by players dealt together)
  swaps?: Record<number, number>;  // bar -> how many times the user asked for a different phrase there
  locked: boolean; mute: boolean; solo: boolean;
  gain: number;             // preview volume 0..1, default 0.8 (does not affect MIDI)
  params: TrackParams;
  midi: MidiProfile;        // section 14
}

interface Project {
  name: string;
  chart: string;            // the chord chart text
  repeats: number;          // times the chart is played, 1..16
  tempo: number;            // BPM, 40..240
  style: string;            // genre id (Appendix A)
  swing: number | null;     // null = the genre's swing
  key: Key | null;          // null = detect
  energy: number;           // 0..1, global intensity
  sectionSeed: number;      // shared take seed of the horn section
  tracks: Track[];
}

interface Arrangement {
  parts: Record<string, Part>;   // by track id
  spans: ChordSpan[]; key: Key; bars: number; len: number; errors: string[];
}
```

### Generation context

Each generator call receives a context:

```ts
interface GenCtx {
  spans; bars; len; key;
  style: StyleId;          // the genre's feel family
  feel: { swing: number; grid: 8 | 16 };
  tempo; energy;
  params: TrackParams;
  rng: RNG;                // seeded from the track seed (or section seed)
  groove: { kicks: number[]; snares: number[] };   // grid ticks of the drummer's kick and backbeat
  inst: InstId; variant: string;
  phrase: 4;
  traits: Traits;          // from the instrument type (section 11)
  shift: number;           // semitones the type moves the range
  plan: BandPlan;          // section 10
  swaps: Record<number, number>;
}
```

### Recipes

```ts
interface PatternDef {
  id: string; name: string;
  family: Family | 'perc';
  styles: StyleId[] | '*';   // feel families it suits; the first listed is its home
  density: 1 | 2 | 3;        // sparse, medium, busy
  role: 'groove' | 'pad' | 'rhythm' | 'line';
  desc: string;
  variant?: string;          // instrument type the randomiser selects with it
  tag?: string;              // recorded-drummer style
  bank?: boolean;            // built from the phrase bank (supports phrase swaps)
  gen?: (ctx) => Part;                                   // one player
  section?: (ctx, players: {inst, ctx}[]) => Part[];     // a horn section, voiced together
}
```

Section recipes have ids starting `hs.`. All horn tracks on the same section recipe are generated together.

---

## 5. Chord charts

### Chart syntax

- Bars are separated by `|` or new lines. Empty bars are ignored.
- A bar of just `%` (or `-`) repeats the previous bar.
- Chords in a bar share it by slot count: 1 slot = 4 beats; 2 = 2+2; 3 = 2+1+1; 4 = one beat each; 5 to 8 slots = eighth notes (padded with holds to 8). More than 8 slots: extras are ignored with a warning.
- `.`, `/` or `%` inside a bar holds the previous chord for that slot. `C . . G` is C for three beats, G for one.
- A slot that cannot be read records an error ("Can't read chord "Xq"") and holds the previous chord, so the form keeps its length.
- A chart that starts with a hold records "Chart starts with a hold".

`expandChart(chart, repeats)` produces `ChordSpan`s in ticks, repeating the bars `repeats` times, and sets `change` by comparing each span's symbol with the previous one.

### Chord symbol grammar

Normalisation first: `♯` to `#`, `♭` to `b`, `Δ` to `maj7`, `°` to `dim`, `ø` to `m7b5`, `6/9` to `69`. `N.C.`, `NC`, `nc` mean no chord.

Then `ROOT QUALITY [/BASS]`, where ROOT and BASS are `A`-`G` with optional `#` or `b`.

QUALITY is read left to right:

1. Optional prefix: `maj`, `Maj`, `MAJ`, `ma`, `M` (major-seventh flag); `min`, `mi`, `m`, `-` (minor third; may be followed by `maj`/`M` for minor-major); `dim`, `o` (minor third, flat fifth, dim7 if a seventh follows); `aug`, `+` (sharp fifth).
2. Optional number: `7`; `9` (7 and 9); `11` (7, 9, 11; on a major-third chord the third is replaced by a sus4); `13` (7, 9, 13); `6`; `69`; `5` (power chord); `2` (add 9); `4` (sus4). The seventh is 9 semitones for diminished, 11 with the major flag, otherwise 10.
3. Any number of modifiers, parentheses, commas and spaces ignored: `sus2`, `sus`/`sus4`, `add9`/`add2`, `add11`/`add4`, `add13`/`add6`, `b5`/`-5`, `#5`/`+5`/`+`, `b9`, `#9`, `#11`, `b13`, `alt` (adds b9, #9, b13, removes the fifth, adds a minor seventh if none), `maj7`/`M7`, `13`, `11`, `9`, `7`.

Anything left unread makes the symbol invalid.

Quality classification, in order: power; sus; minor third + flat fifth + minor seventh = half-diminished; minor third + flat fifth = diminished; minor third = minor; minor seventh = dominant; sharp fifth without seventh = augmented; otherwise major.

Examples that must parse (pitch classes): `C` {0,4,7}; `Bbmaj7` {10,2,5,9}; `F#m7b5` {6,9,0,4}; `G13` {7,11,2,5,4,9}; `Dsus4` {2,7,9}; `E7#9` {4,8,11,2,7}; `Cdim7` {0,3,6,9}; `C6/9` {0,4,7,9,2}; `D5` {2,9}; `AbM9` {8,0,3,7,10}; `C-7` {0,3,7,10}; `C/E` has bass 4. `H7` and `Cxyz` are invalid.

---

## 6. Music theory layer

### Chord tones and functional roles

`chordIntervals(chord)` lists intervals in function order: root, third (or sus), fifth, sixth, seventh, tensions.

`roleInterval(chord, role)` gives the interval for a function with sensible fallbacks, so generators can ask for "the third" of any chord:

| Role | Interval |
| --- | --- |
| R | 0 |
| 3 | third, else sus note, else 7 |
| 5 | fifth, else 6 |
| 6 | 8 if the fifth is flat, else 9 |
| 7 | seventh; else 9 for sixth chords; else 10 for minor, power and sus; else 9 |
| 9 | b9 if present; #9 if present without a natural 9; else 2 |

### Chord scales

`scaleFor(chord, key)` chooses the scale for passing notes among candidates by quality, scoring `fits * 10 + overlap * 7` (fits = chord tones contained, overlap = fraction of the scale inside the key):

| Quality | Candidates (intervals above the root) |
| --- | --- |
| maj | ionian, lydian, mixolydian |
| dom | mixolydian, lydian dominant, mixolydian b13, phrygian dominant, altered, half-whole diminished |
| min | dorian, aeolian, phrygian, melodic minor, harmonic minor |
| hdim | locrian, locrian #2 |
| dim | whole-half diminished |
| aug | lydian augmented, whole tone |
| sus | mixolydian, ionian, dorian |
| power | mixolydian, dorian, aeolian, ionian |

`pentFor(chord)` is major pentatonic for major-third chords (and non-dominant chords without a third), minor pentatonic otherwise.

### Key detection

For each of the 24 keys, sum over chord spans (weighted by duration share):

- fraction of the chord's tones inside the key scale (in a minor key the raised leading note counts only on the V chord);
- +0.35 if the chord is the tonic triad of that key (major tonic must not be a dominant seventh);
- +0.5 if the chord is a dominant on the fifth degree that resolves to the tonic chord next (wrapping round the form);
- +0.03 if the first chord is the tonic.

The highest score wins. Required results: `Dm7 | G7 | Cmaj7 | Cmaj7` is C major; `Am | F | C | G | Am | Dm | E7 | Am` is A minor.

### Pitch helpers

- `nearestPitch(pc, target, lo, hi)`: the pitch of class `pc` nearest `target`, folded into range.
- `pitchAtOrAbove(pc, floor)`, `pitchAtOrBelow(pc, ceil)`.
- `scaleStep(pitch, pcs, n)`: move n scale steps up (or down for negative n).
- `snapToSet(pitch, pcs, dir)`.

### Keyboard and section voicings

`colorIntervals(chord, key, rich)` decides which notes a keyboard (or horn section) voices:

- Power chords: root and fifth.
- `rich 0` (plain): root, third, fifth, seventh (or sixth) and tensions; with five or more notes drop the root, then the fifth.
- Triads (no seventh or sixth) at `rich 1` or `2`: root, third, fifth and tensions, plus a ninth at `rich 2` when the scale has one.
- Diminished seventh: 0, 3, 6, 9. Half-diminished: 3, 6, 10, plus 11th at `rich 2` (or the root).
- Seventh chords at `rich 1` and `2` (rootless): third; for dominants the 13th if written, else at `rich 2` a natural 13 if the fifth is natural and the scale allows it, else the fifth; the seventh; the ninth (written or from the scale), otherwise the root; plus #11/11 up to five notes.

`voiceLead(pcs, prev, center, lo, hi)` places the notes in close position. It tries every note as the bottom in octaves 2 to 6, discards voicings out of range and scores the rest: `|mean - center| * 0.6`, plus `|top - prevTop| * 1.6` and `0.5 * Σ distance of each note to the nearest previous note` when there is a previous voicing, plus 3 for a second at the bottom below MIDI 58, plus 7 for a semitone directly under the top voice. Lowest score wins.

---

## 7. Performance layer: feel, humanising, clean-up

### Swing

Swing moves the off-beat of the swung subdivision later. With `grid` 8 the unit is a beat (eighth-note swing); with 16 it is half a beat (sixteenth swing). `shift = swing * unit / 6`, so swing 1 puts the off-beat at two thirds of the unit (triplet feel). The warp is piecewise linear within each unit:

```
warp(t): base = floor(t / unit) * unit; x = t - base; half = unit / 2
  x < half: base + x * (half + shift) / half
  else:     base + half + shift + (x - half) * (half - shift) / half
```

`unwarp` is its inverse and is used to straighten recorded drum performances before re-swinging them.

### The part builder

Every generator writes through a builder that applies feel and humanising.

- `hum = humanize * 2` (0 to 2).
- `velScale = (0.6 + 0.55 * dynamics) * (0.92 + 0.14 * energy)`.
- `jit(ms)`: random offset in ticks, `gauss() * ms * hum` converted to ticks.
- `vel(v, spread = 5)`: `clamp(round(v * velScale + gauss() * spread * hum), 1, 127)`.
- `note(t, d, p, v, {art, off, abs, raw})`: start at `warp(t) + off`; end at `warp(t + d) + off` (or `start + d` when `abs`); minimum length 8 ticks; velocity humanised unless `raw`; `sustain` is stored as no articulation.
- Controller and bend helpers write points or linear ramps with an easing exponent (`v0 + (v1 - v0) * x^shape`), sampled every 30 ticks for controllers and 12 for bends unless stated.

### Clean-up (finalize)

After generation every part is cleaned so any synth plays it correctly:

1. Drop notes that start at or after the end or end before 0; clip to `[0, len)`; minimum length 6 ticks; clamp velocity.
2. Sort by start, then pitch.
3. For each pitch: two notes at the same tick merge (keep the louder velocity and the longer length); a re-strike within 12 ticks merges into the previous note; otherwise an overlapping previous note is shortened to end 2 ticks before the next.
4. Clamp controller and bend times into range and sort them.
5. Remove any articulation the player's instrument type does not have (section 11).

### Step templates

Many recipes are written as 16-character step strings per bar, one character per sixteenth; `|` and spaces are cosmetic. Each instrument defines its own token alphabet (sections 9.1, 9.4, 9.5, 9.6).

---

## 8. The generation pipeline

`generate(project)`:

1. Parse the chart. With no bars, return empty parts and the error "Type a chord progression to begin".
2. Expand to spans for `repeats` passes; `len = bars * 1920`.
3. Key: the project's key, or detected.
4. Feel: the project's swing or the genre's; the genre's grid; the genre's feel family.
5. Build band plans lazily, one per distinct `track.plan` seed (section 10.4).
6. The drummer sets the groove: take the first `drums` track and compute its kick and snare grid positions (from the recorded drummer or the programmed kit). With no drummer, use the genre's first programmed kit with seed 1234. Every other generator receives this groove.
7. Generate each non-section track with its own seed.
8. Group horn tracks by section recipe id. For each group: section seed = `sectionSeed ^ hashStr(recipeId)`; the section context averages the players' complexity and expression; each player gets a context seeded `sectionSeed' ^ hashStr(inst + index)` and its own type, traits, range shift and octave. The recipe returns one part per player.
9. Clean up every part (section 7) and strip unsupported articulations.

---

## 9. Instrument generators

### 9.1 Programmed drum kit and percussion

Kits and percussion are step grids per voice, one or more bars that cycle. Voice keys map to General MIDI notes (Appendix H). Characters: `x` hit, `X` accent, `g` ghost, `m` soft, `o` open hi-hat, `.` rest.

Velocities before scaling:

| Voice | Rule |
| --- | --- |
| Kick | X 116, m 42 (feathered, not counted as a groove kick), downbeat 108, beat 100, other 90; timing jitter 2.2 ms |
| Snare / side stick | ghost 22 to 36 (sits 40% of the lay-back late); backbeat 98, X 112; optional lay-back in ms (laid-back pocket 14 ms) |
| Hi-hat, ride, shaker, cabasa | X 104, m 58; when a bar has more than 9 hits it is played hand-to-hand with accents 1, 0.52, 0.76, 0.5 × 92; ride 96 on the "and of 2/4", 84 on beats, 66 otherwise; hat 92 on beats, 64 on eighths, 54 on sixteenths; + energy × 8; hats 1.5 ms early |
| Other percussion | X 108, ghost 28 to 44, m 62, other 88 |

Variation and fills:

- Open hat on step 14 with probability `openHat * (0.5 + complexity)`.
- Added ghost notes on weak sixteenths: `ghost * complexity * (0.5 next to a backbeat, else 0.22) * (1 on odd steps, 0.5 on even)`.
- Drop a syncopated kick: 6% + (1 - complexity) × 8%. Add a kick on step 7, 10 or 15: `complexity * 0.22`.
- Jazz comping (swing kit): snare chatter on even steps with probability `0.1 + complexity * 0.22` (40 to 66 on the "and", 26 to 44 otherwise) and a kick "bomb" on step 6, 10 or 14 with probability `0.12 + complexity * 0.2`.
- Fills at phrase ends. `lean = complexity * 0.5 + energy * 0.3 + (0.25 at an eight-bar boundary)`; random r chooses the fill start: none if `r < 0.12 - lean * 0.1`, step 12 if `r < 0.55 - lean * 0.2`, step 8 if `r < 0.9 - lean * 0.15`, otherwise the whole bar at a big boundary or step 8. Swing kits fill on eighths from step 8. During the fill the groove's hats, snare and most kicks stop. Fill strokes: density `0.62 + complexity * 0.3 + energy * 0.1` (first and last always played), voices snare, snare, high tom, high tom, mid tom, floor tom for long fills (or snare/tom or all-snare for short ones), velocity 72 rising to 110 (+6 on beats), a drag before the last accent with probability `0.25 + complexity * 0.3`. A crash and kick land on the next downbeat. A crash also opens the song when it has four or more bars.
- The generator reports every non-feathered kick and every backbeat snare position as the groove.

Percussion recipes use the same engine without fills.

### 9.2 Recorded drummer

Data: `src/engine/data/groove.json`, built by `scripts/build_groove_bank.py` from the Groove MIDI Dataset v1.0.0 MIDI-only archive (CC BY 4.0).

Build rules:

- Only 4/4 performances. Notes are re-timed to 480 PPQ. Each hit is assigned to the bar it sounds in; hits up to 64 ticks before a bar line belong to the next bar (they are early, not late).
- The kit's 22 Roland note numbers fold onto 13 General MIDI voices: 36 kick, 38 snare (snare rim 40 too), 37 side stick, 42 closed hat (22 too), 44 pedal hat, 46 open hat (26 too), 51 ride (59 too), 53 ride bell, 49 crash (55 too), 57 crash 2 (52 too), 50 high tom (48 too), 47 mid tom (45 too), 43 floor tom (58 too).
- Grooves: four consecutive bars of a "beat" performance where every bar has 6 to 110 hits and at least one kick. Up to three chunks per performance (first, middle, last), capped per style (rock 110, funk 90, jazz 80, latin 70, hip-hop and soul 60, New Orleans and pop 40, others 40).
- Fills: the busiest bar of each "fill" clip, at least 4 hits.
- For each groove, swing is estimated from where off-beat hats and rides land: the mean position of hits between 0.8 and 1.43 of the half-unit, mapped so straight = 0 and triplet = 1 (`-1` when fewer than 8 such hits).
- Encoding: per bar, one byte with the hit count, then three bytes per hit: `q = position + 64` (11 bits), voice index (4 bits), velocity (7 bits): `b0 = q >> 3`, `b1 = (q & 7) << 5 | voice << 1 | vel >> 6`, `b2 = (vel & 63) << 2`. Bars are concatenated and base64-encoded. Records hold style, BPM, drummer number, performance index, mean hits per bar, swing at eighth and sixteenth level.

Playback rules:

1. Candidates: grooves of the recipe's style (all grooves if none). Weight each by tempo fit `exp(-|log2(bpm / tempo)| * 3)`, swing fit `exp(-|grooveSwing - projectSwing| * 4)` and busyness fit `exp(-|densityPercentile - (0.15 + complexity * 0.7)| * 2.2)`. Choose by weight from the best third (at least 4).
2. A second chunk from the same performance plays bars 4 to 7 of every eight, so long arrangements breathe like a real take.
3. Fills come from the same style (widened to similar tempo when there are fewer than 6), preferring the same drummer when that drummer has 6 or more.
4. Each hit: straighten it with the recording's own swing (`unwarp`), find the nearest sixteenth `q`, place it at `q + (straight - q) * clamp(humanize * 2, 0, 1)`, then apply the project's swing. Humanize 0 snaps to the grid; 0.5 and above keeps the drummer's timing. When the recording's swing matches the project (within 0.08) and humanize is at least 0.5, the original timing is used unchanged.
5. Velocity: the recorded velocity × `velScale`.
6. At a phrase end a fill is played with probability `0.35 + complexity * 0.35 + energy * 0.15 (+0.2 at an eight-bar boundary)`. The groove carries on until the fill's first non-cymbal stroke, but no later than beat 3 (beat 4 for small boundaries), minus 30 ticks; then the fill plays. A crash and kick land on the next downbeat unless the recording already has one there.
7. Groove for the bass: kicks with velocity above 40 and snares above 75, snapped to the sixteenth grid.

### 9.3 Bass

#### Token language

Bass recipes are written as 16-step templates:

| Token | Plays |
| --- | --- |
| `R` | root (the chord's bass note for slash chords); slapped on slap recipes |
| `r` | soft root (-14 velocity) |
| `8` | octave above the root (+4; popped and short on slap recipes) |
| `5` `3` `6` `7` | that function above the root (the fifth drops an octave 45% of the time when the root is high; the seventh drops 50% of the time when more than 9 semitones above) |
| `c` | any of the first four chord tones near the previous note |
| `s` | one scale step from the previous note towards the next root |
| `n` | the next chord's root (pickup) |
| `a` | an approach note into the next attacked root |
| `x` | dead note (muted, 45 ms, velocity 34 to 50, at the previous pitch) |
| `-` | hold |
| `.` | rest |

#### Realisation rules

1. Per bar, use the recipe's bars in order. At a phrase end use a fill bar with probability `0.55 + complexity * 0.4`; otherwise swap in a random written bar with probability `complexity * 0.25`.
2. **Roots on changes.** At every chord change, if the template already attacks a root there, fine. If it holds a note across the change that started one or two steps earlier, that note becomes an anticipation: it plays the next chord's root early (the push across the bar line every bassist plays). Otherwise the token at the change becomes `R`.
3. Dead notes (recipes that allow them): a rest directly before an attack becomes `x` with probability `complexity * 0.3 * ghostTrait`.
4. Register: base MIDI 28 (33 for melodic recipes) + octave × 12 + type shift. A root is the bass pitch class at or above the base, raised an octave when that is nearer the previous root and stays within base + 15.
5. Velocity by metric weight 82, 87, 95, 103 plus the recipe's offset. Gate (length fraction) per recipe; at least 0.92 for notes of three or more steps.
6. Approach notes choose among `[target-1, target+1, scale below, scale above, target-5, target+7]` with weights `[35, 18, 18, 10, 14, 5]`, skipping notes out of range or equal to the previous note.
7. Timing: the recipe's lay-back in ms (default 3; dub 8, behind-the-beat 16) plus 5 ms jitter.
8. Ornaments, in priority order:
   - **Glissando** (types with a `gliss` trait: fretless, upright, synth): if the previous note ended less than 60 ms ago and the interval is at most 5 semitones, with probability `expression * 0.3 * gliss`, bend from the previous pitch (clamped to ±2) to 0 over 60 to 120 ms. Articulation `gliss`.
   - **Slide into a root** on a beat at a chord change: probability `expression * 0.2 * recipeSlide * slideTrait`; bend -2 to 0 over 55 to 95 ms. Articulation `slide`.
   - **Hammer-on** on eighths and above (not `r`): probability `expression * complexity * 0.16 * graceTrait`; a 48 ms grace note one scale step below, 38 ms early, 14 softer; the main note is `legato`.
9. **Vibrato** on notes of three beats or more: probability `expression * 0.45 * vibTrait`; zero until halfway, then a ramp to `(0.3 + expression * 0.25) * min(1.6, vibTrait)`.

#### Special bass recipes

- **Kick Lock** builds its template from the drummer's kicks: beat 1 is `R`; each kick becomes `R`, `8`, `5`, `7` or `c` (weights 48, 14 + 14·cx, 14, 10 + 10·cx, 14·cx); a note is held for 2 steps (3 before a beat); `a-` on step 14 with probability `0.45 + 0.35·cx`, else `a` on step 15 with `0.25 + 0.3·cx`; phrase ends become `7 x/- s a` with probability `0.4 + 0.4·cx`.
- **Walking Four** (and Two-feel): per segment of unchanged harmony, start on the root (nearest the previous note, range 28 to 50 plus octave and shift). Walk towards the next root: on strong beats prefer chord tones within 7 semitones in the walking direction (nearest 75% of the time), otherwise scale steps; turn at the edges of the range; turn around halfway when the target is too close. The last beat is an approach: `[n-1, n+1, scale below, scale above, n-5, n+7]` weighted `[30, 22, 20, 14, 10, 6] / (1 + distance * 0.35)`. Quarter notes, 90% length, velocity 98 on beats 2 and 4, 88 otherwise, +4 on beat 1, 3 ms early, an occasional 1-semitone scoop (8%), and a swung dead note between beats with probability `complexity * 0.16`. Two-feel plays half notes on root and fifth (root again 25%) with a pickup eighth into the next chord with probability `0.3 + 0.4·cx`.
- **Phrase bank: Bass lines**: section 10.5.

### 9.4 Guitar

#### Fretboard voicings

Standard tuning `[40, 45, 50, 55, 59, 64]`. Voicings are found by searching the fretboard, so strums use real shapes and real string order.

Kinds:

| Kind | Strings | Required notes |
| --- | --- | --- |
| `full` | contiguous run of at least 4 strings reaching string 5 or 6, bass note lowest | third, seventh (or sixth), bass note, fifth if no seventh |
| `top4` | 3 or 4 contiguous strings from string 3 up, reaching string 5 or 6 | third, seventh, root if no seventh |
| `triad` | exactly 3 strings from string 4 up | same as top4 |
| `shell` | bass on string 6 or 5, then adjacent strings from string 3, at most 4 notes | third, seventh, bass note lowest |
| `power` | root on the low E (or A when above fret 8), fifth and octave | root, fifth |

Search: for every window start 0 to 12, every string takes either nothing, an open string (window start ≤ 2) or a fret in `[max(1, start), start + 3]`, using only chord tones and the bass note. A shape needs at least 3 strings and at most 4 fingers (a barre at the lowest fret counts once when there are no open strings; adjacent strings at the same fret share a finger). Scores:

- full: `(strings - 4) * 3 + 2 if it reaches string 6`, `+4` for open position (average fret ≤ 3), `+1.5` for open strings in open position, `-0.35 × average fret`;
- top4: `+2` for four strings, `-0.5 × |average fret - 7|`, `-3` for open strings;
- triad: `-0.45 × |average fret - 8|`, `-3` for open strings;
- shell: `+1` for four notes, `-0.3 × |bass fret - 5|`, `-2` for open strings;
- all kinds: `-1.2` per doubled third, `+1.8` per tension, `+0.5` if the fifth is present, `+0.6` per distinct pitch class.

The best 40 are kept. When choosing, each candidate's score is reduced by `|average fret - previous| × 0.5` (full) or `× 0.8` (others) and, for non-full kinds, by `|top note - previous top| × 0.35`; the second-best is taken 30% of the time when within 1.2. If a kind has no shape, fall back to shell, top4, triad, then power.

Required results: G major full = `320003` or `320033`; C major full = `x32010`; every voicing of F#m7b5, Bb13, Ebmaj9, C7#9, Abm7, D/F#, Gsus4, B7alt in every kind spans at most 3 frets.

#### Strum token language

| Token | Plays |
| --- | --- |
| `F` / `f` | full strum, accented / light |
| `m` | muted scratch |
| `S` / `s` | short stab, accented / light |
| `P` / `p` | palm mute on the low three strings |
| `B` / `b` | bass string / alternate bass (the fifth on strings 2-3) |
| `T` / `t` | pluck the top three strings together |
| `A` | pinch: bass note and top strings |
| `1`-`6` | pick one string of the shape (1 = lowest) |
| `-` / `.` | let ring / stop all strings |

Rendering:

- Direction: on sixteenth recipes even steps are down-strokes; on eighth recipes beats are down-strokes; some recipes force one direction. Down-strokes play strings low to high; up-strokes high to low and catch only the top 4 (`F`) or 3 (`f`) strings.
- A strum spreads its strings over `lerp(24, 13, complexity)` ms (55 ms for lazy ballad strums) × 0.85 to 1.2, starting 40% of the spread early; each later string is 4% softer ± 3.
- Velocities: `F` 98 down / 88 up; `f` 76 / 68 (the top string is skipped on down-strokes of 5-6 string shapes; weak light strokes are skipped with probability `(1 - complexity) * 0.12`); scratches 40 to 54, 32 ms, 9 ms spread, low four strings down / top three up; stabs 102 / 82 over the top five strings, 11 / 9 ms spread, length `min(written, 2 steps) × 0.62 / 0.5`; palm mutes 92 / 74, 6 ms spread, length `min(written, 2 steps) × 0.55`; bass string 92; alternate bass 84; top-string plucks 84 / 68; picked strings 84 for the thumb strings and 72 for the others (+6 on beats). Backbeat strums (steps 4 and 12) are 4 louder.
- **Strings ring until re-struck.** Each string remembers its sounding note; a new attack on that string, a `.`, a scratch or stab, or a chord change (12 ms before the new chord) cuts it.
- Anticipation: on recipes that allow it, an attack one or two steps before a change, held across it, plays the next chord.
- Stabs can slide in from a fret below: probability `expression * recipeSlide * 0.3 * slideTrait`, bend -1 to 0 over about 54 ms.
- **Twelve-string** type: on the four lowest strings an extra note an octave higher sounds 7 ms later at 82% velocity.

#### Single-note lines

Guitar lines (riffs, answer licks, bank leads) are played either muted (palm on the bridge: half length, `mute`) or open:

- slur (legato) into a following stepwise note with probability `0.3 + expression * 0.3`;
- **slide** from the previous note when it ended less than 70 ms ago and is within 5 semitones: probability `expression * 0.5 * glissTrait` (slide guitar), bend from the previous pitch to 0 over 70 to 130 ms;
- **bend up into the note** on notes of two steps or more: probability `expression × (0.32 for three steps or more, 0.14 for two) × bendTrait`, from -2 or -1 semitones over 110 to 190 ms;
- slide into accents with probability `expression * 0.3 * slideTrait`;
- vibrato on notes of a beat or more with probability `expression * 0.6 * vibTrait`, depth `0.6 × min(1.6, vibTrait)`, starting at 40% of the note.

### 9.5 Keys

#### Token language

Right hand: `C` chord accented, `c` chord, `S` stab accented, `s` stab, `t` top note, `o` top note in octaves, `a` / `d` next arpeggio note up / down, `g` ghosted low notes, `-` hold, `.` release.

Left hand: `R` root, `r` soft root, `O` octaves, `5`, `8` (octave up), `3` (tenth), `7`, `6`, `a` approach, `n` next root, `-`, `.`.

Rendering:

- Per bar a written bar is chosen in order, or at random with probability `complexity * 0.3`; at a phrase end a fill bar with probability `0.35 + complexity * 0.4`. Changes are enforced as for guitar (anticipation or a forced chord).
- The right hand re-voices on every chord change with `voiceLead` (richness per recipe, centre 64 unless stated, range 48 to 82, all + octave × 12).
- Chord velocities: `C` 92, `c` 76, `S` 98 (length `min(written, 2 steps) × 0.55`), `s` 78 (× 0.5); per voice +6 on top, -1 bottom, -6 inner; metric +6 downbeat, +3 beat, 0 eighth, -4 sixteenth. Single notes: `t` 80; `o` 90 with the octave below at 82; arpeggio notes 72 cycling through the voicing and the octave of the bottom note; `g` two low notes at 36 to 48 for 50 ms.
- Rolled chords (recipes with a roll): notes from the bottom up over `roll × (0.6 to 1.3)` ms, starting 30% early.
- A crushed grace note into the top voice (a scale step below, 34 ms early, 45 ms) with probability `expression * complexity * 0.28`.
- Left hand from MIDI 36 (+ octave): roots stay within a fifth of the previous root; velocity 90 on the downbeat, 82 on beats, 74 otherwise.
- **Sustain pedal** (pedalled recipes): on every new voicing lift the pedal 12 ms after the change and catch it again 85 ms after; lift at the end.
- **Organ** recipes play at fixed velocity (RH 92, LH 88) and draw an expression swell per bar: from `0.5 + energy * 0.15` up to that plus `0.2 + expression * 0.25 × (0.6 to 1.2)` on even bars (easing in), back down on odd bars.

### 9.6 Horns

#### Ranges

Each horn has an absolute and a comfortable range and a default lead centre (Appendix H). The instrument type's shift moves all of them (lead trumpet +4, flugelhorn -3, soprano +7, bass trombone -7, piccolo +12).

#### Horn events

Writers produce abstract events `{t, d, p, kind: 'stab' | 'long' | 'line', acc, start, end, fall, shape}` with `shape` in `natural`, `swell`, `fp`, `hairpin`, `dim`. A renderer turns each player's events into notes, controllers and bends.

#### Section voicing

Section recipes write one lead line and voice the other players under it, ordered high to low: flute, trumpet, alto, tenor, trombone, bari.

- **Close**: if the lead note belongs to the chord's colour set (rich 1), each lower voice takes the next colour tone below (the second voice at least 2 semitones under the lead, never the lead's pitch class; with three-note sets the last voice doubles the lead an octave down). If the lead is a passing tone, lower voices move in parallel diatonic thirds below it.
- **Drop-2**: close voicing with the second voice dropped an octave.
- **Spread**: drop-2 with the lowest voice replaced by the bass note.
- **Octaves**: everyone plays the lead line with fixed octave offsets: flute +12, trumpet 0, alto 0, tenor -12, trombone -12, bari -24 (relative to the lead instrument).

Pitches are folded into the player's comfortable range (octaves) or absolute range (harmony), then shifted by the player's octave setting.

A lead "top note" for stabs and pads is chosen among the 3rd (weight 2.4), 5th (2), 7th (2.2; 0.25 on triads), 9th (2 on seventh chords, 0.6 otherwise) and root (1.6), each divided by `1 + |distance from previous| × (1 - move) × 1.2` and by `1 + |distance from centre| × 0.08`.

#### Section writers

- **Punch Stabs**: a stab cell per family (alternating two cells), weak stabs dropped with probability `(1 - complexity) * 0.4`, odd bars left empty with probability `0.15 + (1 - complexity) * 0.2`; phrase ends use an ending cell with a long forte-piano note that falls off with probability `0.35 + expression * 0.4`.
- **Warm Pads**: one long note per two bars of unchanged harmony; alternate notes breathe half a beat early; shapes swell, hairpin, natural weighted 3, 2, 1.5; drop-2 or spread voicing.
- **Swell and Hit**: a forte-piano crescendo through the back two or three beats of every bar (every other bar at low complexity) landing as a stab on the next downbeat; occasional off-beat stabs between.
- **Unison Riff / Harmonised Riff / Call and Answer**: the riff line (section 9.7) in octaves, in close harmony, or only in answering bars.
- **Off-beat Pulses**: short voiced notes on every off-beat.
- **Soli**: an improvised line (section 9.7) harmonised in close voicing.
- **Guide-tone Lines**: each player gets its own slow guide-tone line (alternating starting on 3rds and 7ths), re-breathing on alternate notes.
- **Band Hits**: the section plays the band plan's shared accent figure (section 10.4).
- **Phrase bank riffs / harmonised / answers**: section 10.

Solo recipes (one player): Lead Line, Blues Licks, Fills, Answer Phrases, Long Tones (a guide-tone counter-melody), and the phrase-bank lead, answers and fills.

#### The horn renderer

Constants per player: a personal timing bias of -4 to +5 ms; jitter 3 ms in sections, 5 ms solo. `D(v) = clamp(v × (0.55 + dynamics × 0.5), 0.05, 1)`; `pitchLift = clamp((pitch - 60) / 60, -0.1, 0.15)` (higher notes take more air). `solo` factor 1 for the lead player, 0.35 for inner voices.

For each event, in time order:

1. **Classify.** Short: a stab, or at most two steps with at least a step of space after. Long: a beat or more and not a stab.
2. **Fall decision.** Use the event's fall flag if `chance(min(1, fallTrait))`. Types with `fall > 1` also fall off accented phrase-end notes of three steps or more followed by a beat of space, with probability `(fallTrait - 1) × 0.3`.
3. **Short notes**: length `0.7 × written` for long stabs, else `min(written, 2 steps) × 0.62` (accented) or `× 0.5`; velocity 110 / 94; articulation marcato / staccato; one dynamics point at `D(0.92 or 0.76 + pitchLift)`.
4. **Other notes**: slur into the next note if it follows within 20 ticks, is a line note and moves at most 4 semitones, with probability 0.35 (section) or 0.6 (solo). Length: long notes `0.97 ×` when connected, else `0.93 ×`; slurred notes run 14 ticks into the next; others `0.86 ×`. Velocity 104 accented, 88 otherwise, 12 less when slurred into (legato).
5. **Grace note** (solo players, unslurred notes on a beat, at least 60 ms after the previous note): probability `expression × complexity × 0.14 × graceTrait`; a scale step below, 36 ms early, 46 ms long; the main note becomes legato.
6. **Glissando** (trombone types): when the previous note ended less than 130 ms ago and is within 5 semitones, probability `expression × 0.4 × glissTrait`; bend from the previous pitch (clamped ±2) to 0 over 60 to 120 ms (at most half the note); articulation `gliss`.
7. **Scoop** otherwise, on non-short notes that start a phrase, are accented or are long, at least 25 ms after the previous note: probability `expression × (0.3 in jazz, blues, funk, soul, neo-soul, else 0.14) × solo × scoopTrait`. A quick scoop is -0.5 to -1.1 semitones over 55 to 105 ms; with probability `min(0.8, 0.3 × bendTrait)` it is instead a slow bend of -1 to -2 over 130 to 210 ms (articulation `bend`).
8. **Dynamics shape** for non-short notes:
   - not long: one point at `D(0.9 or 0.74 + pitchLift)`;
   - `swell`: ramp `D(0.32)` to `D(0.84 + lift)`, easing in;
   - `fp`: `D(0.96)` attack, down to `D(0.34)` between 60 and 170 ms, then up to `D(1)` at the end;
   - `hairpin`: up to `D(0.86 + lift)` at 55% of the note, back to `D(0.4)`;
   - `dim`: from the peak down to `D(0.3)`;
   - `natural`: tongued attack at the peak, settle to 84% over `min(140 ms, 30%)`, then lean to 0.78 (phrase end), 1.08 or 0.9 of that.
9. **Vibrato** on long notes longer than 380 ms that do not fall or shake: probability 0.9 (lead) or 0.5 (inner). Depth `(lead ? 0.35 + expression × 0.5 : expression × 0.25) × (1.15 in ballad and bossa) × vibTrait`, skipped below 0.08. It starts at `max(38% of the note, 220 ms)` and ramps in over 60% of the remainder; it returns to 0 at the end.
10. **Shake** (lip trill): long notes over 380 ms that are accented, forte-piano, or phrase ends (for types with `shake > 1`): probability `expression × 0.4 × shakeTrait × solo`. From 40% of the note, pitch alternates 0 and +1.7 semitones every 62 ms. Articulation `shake`.
11. **Doit** (rip upward off the end): phrase-end notes followed by at least half a beat of space: probability `expression × 0.22 × doitTrait × solo`. Bend 0 to +2 over the last 120 to 180 ms, dynamics fading to `D(0.3)`. Articulation `doit`.
12. **Fall**: bend 0 to -2 over the last 140 to 230 ms (at most 55% of the note), dynamics falling from `D(0.85)` to `D(0.15)`. Articulation `fall`.
13. **Tone colour**: if the note has no articulation (or marcato) and was not bent, **growl** accented notes with probability `0.4 × growlTrait × (0.4 + expression)` (+5 velocity); else **subtone** unaccented notes below velocity 96 that sit in the low register (at or below the comfortable bottom + 9, raised by `(subtoneTrait - 1) × 6`) with probability `0.45 × subtoneTrait` (-9 velocity).

### 9.7 Melodic line generators

**Improvised line (`soloLine`)**, per four-bar phrase:

- Choose two rhythm cells A and B from the family's cell list and a form among `aaba`, `abab`, `aabc`, `abac`; each phrase restarts near the middle of the range (`cur = 0.45 × cur + 0.55 × centre`).
- Per bar: answering mode skips the first half of each phrase; fills mode plays only the back half of every second bar. Otherwise a bar (not the first, not the phrase end) is left empty with probability `space × (1.4 - complexity)`. The phrase-end bar uses a cadence cell. Below complexity 0.3 every third note of busy cells is dropped. A gap of a beat or more splits phrases (a breath).
- Pitches. Strong notes (the first, long ones, on a half-bar, accented, or followed by two steps of space) take chord tones: 3rd weight 3; 5th 2 (2.5 if last); 7th 3 (1.2 if last; 0.5 on triads); root 1.4 (2.6 if last); 9th 1.8 above complexity 0.35, else 0.2; each divided by `1 + distance / 3` from a target 2 or 3 semitones further in the current direction, and × 0.35 for repeating the previous note. Direction turns at the range edges and 18% of the time. Weak notes walk by scale step (or blues scale) towards the next strong note; the last may be a chromatic approach (22%, not in ballads or blues mode).
- A note that starts within half a beat of a chord change and is held across it belongs to the next chord.

**Riff (`riffLine`)**: a one- or two-bar motif from cells, with pitches as degrees on a pentatonic ladder (steps -2, -1, 0, +1, +2 weighted 1, 3, 1.2, 3, 1; the last note of the motif lands on a stable degree). Each bar the motif is re-fitted to the chord: major or minor pentatonic from the chord root below the centre, folded into range. At phrase ends the last two notes vary. Answering mode plays odd bars only.

**Guide-tone line (`guideLine`)**: one note per segment of unchanged harmony within a bar, alternating between the 3rd and the 7th (the 5th on triads), whichever is nearest the previous note; jump up an octave when the line sinks more than 6 semitones below the centre.

---

## 10. The phrase bank and the band plan

The phrase bank gives many thousands of distinct, chord-fitting phrases that combine well.

### 10.1 Rhythm cells

Each feel family maps to one of five rhythm families: `funk` (funk, afrobeat, neo-soul), `eight` (pop, rock, soul, reggae), `swing` (jazz, blues), `slow` (ballad), `latin` (bossa). Each has 14 to 18 hand-written base cells (Appendix F). Every base cell is expanded into variants:

| Variant | How |
| --- | --- |
| full | as written |
| back ("pickup") | only the second half; kept if it has 2+ attacks |
| front ("tag") | only the first half, the last attack accented and held to step 12; 2+ attacks |
| shift ("late") | the whole figure an eighth later |
| thin ("sparse") | odd sixteenths dropped (and weak eighths on busy cells); for cells with more than 3 attacks |
| push ("pushed") | the last on-beat attack (step 4 or later, with nothing in the two steps before) arrives an eighth early and is held over |

Holds with no note before them become rests. Duplicates are removed. Ids are the family's first two letters, the base number and the variant's initial (`fu03b`); names read "Sixteenth 03 pickup". This yields 283 rhythms.

### 10.2 Shapes

- **24 line shapes**: a contour (rise, fall, arch, dip, flat, zigzag, sigh) combined with a way of filling the notes between anchors (scale steps, chord tones, pentatonic, blues scale, neighbour tones, enclosure, repeated note, chromatic run, octave leaps), each with home styles (Appendix F).
- **8 bass schemes**: Roots, Root and fifth, Octaves, Chord tones, Walk-up, Pedal, Approach, Top-down.
- **4 comping touches**: Stabs, Rings, Scratch, Mixed.

Total distinct phrases: rhythms × (24 + 8 + 2 × 4) = 11,320 across the five families.

### 10.3 Playing a line phrase

`playLine(rhythm, shape, barStart, state)`:

1. Collect the rhythm's attacks (skip any under "N.C.").
2. Base pitch `round(0.55 × current + 0.45 × centre)`; span `6 + 6 × complexity` semitones. Each attack's target is `base + contour(i / (n-1)) × span`, where rise = x, fall = -x, arch = sin(πx), dip = -sin(πx), flat = 0, zigzag = 0.6x + 0.35 on odd notes, sigh = 0 for the first note then 1 - 0.9x.
3. Anchors (first, last, accented, a beat or longer, or on a half-bar) take the chord tone (colour set plus root) nearest their target, avoiding a repeat of the previous anchor (except the repeated-note shape); the last note prefers root, third or fifth.
4. Notes between anchors follow the shape's fill rule: step (scale steps from the next anchor), chord (nearest colour tone), pent / blues (nearest pentatonic / key blues-scale tone), neighbour (alternate scale steps above and below), enclose (one above or a semitone below the target), repeat (same pitch), chromatic (semitone steps into the target), octave (jump an octave).

### 10.4 The band plan

A plan, built from a seed, says bar by bar who speaks:

- Slots: `L` lead speaks, `A` answer speaks, `T` everyone plays the same phrase (tutti), `-` space.
- Forms: `LALA`, `LLAT`, `LALT`, `L-AT`, `LLLA`, `LAL-`, `LLAA`, `LATL`. An eight-bar cycle is one form followed either by the same form ending in `T` (50%) or another form.
- Two **accent figures** (sparse rhythms with 2 to 4 attacks, full or pushed) that comping players and the horn section can hit together on alternate bars.

Players dealt together share a plan seed (`track.plan`), so their phrases fit; a preset or a randomize deals one plan to the whole band.

### 10.5 Roles

For each phrase of four bars a player picks rhythms A (full/shift/thin), B (full/push/thin, different from A), a tag (front/push) and a pickup (back), and two shapes. Rhythm choice weights `exp(-|attacks - (2 + 6 × complexity + 1.5 × energy)| × 0.35)`; shape choice weights 3 when the shape is at home in the style, 0.5 when it belongs elsewhere, 1.2 for general shapes.

| Role | Speaks |
| --- | --- |
| lead | in `L` bars: A on the first bar, A or B on the second, B after, the tag on the phrase's last bar |
| answer | in `A` bars: a full reply after a lead bar, otherwise the pickup |
| riff | every bar: A and B alternating, the tag to close |
| fills | the pickup in bars that are not `L`, and in every second bar |

In `T` bars every role plays the same phrase, dealt from the plan seed, each in its own register.

Bass from the bank: per phrase rhythms A (full/thin/push) and B (full/thin/shift) alternate with one scheme; the phrase's last bar uses Walk-up. Tokens: the first attack `R`; the last attack at step 10 or later (with 3+ attacks) is `a` (75%) or `n`, except in Pedal; the rest follow the scheme (Roots: `R` on beats, `r` off; Root and fifth: alternate; Octaves: alternate `R`/`8`; Chord tones: `3 5 7 5`; Walk-up: `s`; Pedal: like Roots; Approach: `R` on beats, `c` off; Top-down: `8 7 5 3`). Gate by family: funk 0.6, eight 0.82, swing 0.86, slow 0.95, latin 0.86; dead notes on funk and eight.

Comping from the bank: one touch per take. Guitar joins the plan's accent figure on even bars and keys on odd bars; in the other bars each deals five rhythms and keeps the one that collides least with that bar's accent figure, so the two interlock. Guitar voicing kind: shell (swing), top4 (funk, latin), full otherwise; sixteenth strumming on funk. Keys richness 2 for swing and latin (no left hand in swing), pedal and 24 ms roll on slow.

### 10.6 Phrase swaps

`swapPhrase(project, trackId, bar)` increments `track.swaps[bar]` (for every horn on the same section recipe). Generators that see a swap count for a bar re-deal that bar from a fork named `swap{bar}:{count}`, excluding the previous rhythm and (for comping) the previous touch, and leave every other bar untouched. Changing a player's recipe, take or applied take clears its swaps.

---

## 11. Instrument types and their habits

Each instrument has types (Appendix B). A type sets:

- the General MIDI program sent with the track;
- the articulations it can play: any other articulation a generator writes is removed from its notes;
- **traits**: multipliers on how often it uses expressive devices (scoop, fall, doit, shake, gliss, vib, growl, subtone, slide, ghost, bend, grace). Neutral values are 1 for scoop, fall, vib, slide, ghost, grace and 0 for doit, shake, gliss, growl, subtone, bend. For horns, bass and guitar a trait is forced to 0 when the type lacks the matching articulation (fall, doit, shake, gliss, growl, subtone, bend, slide, ghost);
- a range shift in semitones;
- a one-line description shown in the inspector.

Examples of how types differ in output (from the acceptance tests): lead trumpet plays shakes on long tones, flugelhorn never shakes; harmon mute never falls or shakes; tenor trombone slides; rock-and-roll tenor growls; breathy tenor plays subtone and never growls; fretless bass glides; slap bass pops; synth bass has no dead notes; distorted lead guitar bends; slide guitar glides; twelve-string plays at least 1.4 times as many notes as six-string for the same strum; flugelhorn sits lower than lead trumpet; five-string bass reaches below MIDI 28.

---

## 12. Genres

A genre (Appendix A) has: an id and display name, a menu group, a **feel family** (one of the 11 `StyleId`s, which decides which recipes fit), a default tempo, swing and grid, an ordered list of recorded-drummer styles, and optionally a list of favoured recipes. A recipe fits a genre when its styles include the genre's feel family or the genre favours it. Changing genre sets the genre's tempo, resets swing to the genre's, and re-deals all unlocked players.

---

## 13. Smart randomize, re-rolls, phrase swaps, takes and band presets

### Recipe weight

```
weight = max(0.25, 1 + (density - 2) × (energy - 0.5) × 1.6)     // busier recipes come forward with energy
       × 2.6  if the recipe's first-listed family is the genre's family
       × 3.2  if the genre favours the recipe
       × 5 / 2.2 / 0.25 for recorded drummers: the genre's first drum style / another listed style / not listed
```

The pool is the recipes that fit the genre (all of the instrument's recipes if none fit).

### Randomize band (`smartRandomize`)

1. Draw a new plan seed for everything dealt in this pass.
2. Drums, percussion and bass (unlocked): one recipe each by weight.
3. Guitar and keys (unlocked) in random order, sharing a budget. Locked comping players count first. Weight modifiers: a busy recipe when one is taken × 0.08; a pad when one is taken × 0.15; a line when one is taken × 0.1; a line when nobody holds the harmony yet and there are fewer than two comping players × 0.3; medium or busy when the budget is 3 or more × 0.4; sparse when the budget is 2 or more × 1.8.
4. Horns (unlocked). With one horn, it becomes a soloist 60% of the time; with three or more free horns, 35% of the time one of tenor, alto, trumpet or flute does. The soloist takes a non-section recipe (fills, answers and bank lead × 1.6; busy ones × 0.3 when a comping line exists). Everyone else shares one section recipe (or the locked section's recipe): when there is a soloist or a comping line, line recipes × 0.15 and others × 1.4, except bank answers, which get × 5 behind a bank lead; bank answers × 0.2 with no lead; busy × 0.4 when the comping budget is 5 or more. A new section seed is drawn unless a section is locked.
5. Applying a recipe gives the track a new take seed, the recipe's suggested type (and its program) if the instrument has it, the new plan seed, and clears its phrase swaps.

### Per-player re-roll

- **New take**: a new seed; for a section horn, a new section seed for the whole section.
- **New recipe**: a different recipe by weight (section recipes for a section horn, moving every unlocked horn on that section together).

### Saved takes

A take stores `{id, name, inst, patternId, seed, sectionSeed, variant, params, style}`. Applying it to a player of the same instrument restores the recipe, seed, type and feel (and the section seed for section recipes); because generation is deterministic, the same performance re-fits to any progression. Randomize can optionally deal saved takes into unlocked, non-section players (each with probability 0.45).

### Band presets

A preset is `{id, name, genre | null, desc, tempo?, swing?, energy?, players: [{inst, variant?, recipe?, params?, midi?, gain?}]}` (Appendix D). Applying one:

1. Replace the band with one track per player, all sharing a new plan seed; channels are assigned without clashes (drums and percussion on 10).
2. Fixed recipes and types are applied as given; players without a recipe are filled by `smartRandomize` with the fixed players locked.
3. A preset with a genre sets the genre, its tempo (or the preset's) and the genre's swing; `null` keeps the current genre and tempo. Energy is applied if given. The chart is kept.

Users can save the current band as a preset (all players with their type, recipe, feel, MIDI profile and gain, plus genre, tempo, swing and energy) and delete their own.

---

## 14. MIDI output

### Profiles

Each track's MIDI profile:

```ts
interface MidiProfile {
  preset: 'gm' | 'mod' | 'breath' | 'anysynth' | 'keyswitch' | 'notes' | 'custom';
  channel: number;           // 1..16
  program: number;           // 0..127, from the instrument type
  sendProgram: boolean;
  dynCC: number[];           // controllers that carry the dynamics curve
  vibTarget: 'cc' | 'bend' | 'aftertouch' | 'off';
  vibCC: number;
  vibDepth: number;          // semitones, when vibrato is drawn into pitch bend
  sendBends: boolean; bendRange: number; sendBendRange: boolean;
  pedal: boolean;
  keyswitch: boolean; ksMap: Partial<Record<Art, number>>;
  velMin: number; velMax: number;
}
```

The six presets are in Appendix E. Editing any field marks the profile `custom`.

### Rendering a part to channel messages

Each message carries an order key used to sort messages at the same tick:

| Order | Message |
| --- | --- |
| 0 | program change (if enabled) and the bend-range RPN: CC101 0, CC100 0, CC6 range, CC38 0, then CC101 127, CC100 127 (RPN null) |
| 1 | keyswitch note-on |
| 2 | controllers, aftertouch, pitch bend |
| 3 | note-off |
| 4 | note-on |
| 5 | keyswitch note-off |
| 6 | sustain pedal down (so a lift and re-catch at one tick lift first) |

Rules:

- Velocity is mapped into `[velMin, velMax]`.
- **Keyswitches**: before each note whose articulation (or `sustain`) differs from the last keyswitch sent, a keyswitch note-on 10 ticks earlier (velocity 100) and its note-off 4 ticks after the note starts.
- **Dynamics**: `round(18 + v × 109)` to every controller in `dynCC` (18 is a floor so quiet passages never mute a patch); repeated values are skipped.
- **Pedal**: CC64 127 when `v >= 0.5`, else 0, if enabled.
- **Vibrato** as a CC (`round(v × 127)` to `vibCC`), as channel aftertouch, or drawn into pitch bend: every 10 ticks between vibrato points, `bend = baseBend + sin(2π × 5.6 Hz × time) × depth × vibDepth`.
- **Pitch bend** value `8192 + clamp(semitones / bendRange, -1, 1) × 8191`, repeated values skipped.

### Standard MIDI files

- 480 ticks per quarter.
- One track: format 0 with title, tempo, 4/4 time signature and track name.
- Several tracks: format 1 with a conductor track holding the title, tempo, time signature and a marker for every chord change (the chord symbol), followed by one track per player named after its instrument.
- Every track's end-of-track is exactly at the arrangement length, so clips loop cleanly in a DAW.
- The whole-band file contains all unmuted players. Single-part files contain one player. "Each part" saves one file per unmuted player (or per soloed player when any is soloed).
- File names: `<session>.mid` and `<session>-<Instrument>[-n].mid` (n numbers duplicate instruments), where the session name keeps letters, digits, `_`, `-` and spaces, with spaces turned into `-` (`sideman` when empty).
- Drums and percussion use General MIDI drum notes on channel 10. Horn parts are written at concert pitch.

---

## 15. Reading chords from a MIDI file

Dropping or opening a `.mid` file replaces the chart with chords read from it:

1. Parse the file (formats 0 and 1, running status, note-on velocity 0 as note-off; SMPTE time division is refused). Ignore channel 10.
2. For each half bar (up to 64 bars), weight each pitch class by how long it sounds in the window (× 1.6 for notes below MIDI 52). The bass is the low note (below 52) held longest, else the lowest note sounding for at least 20% of the window.
3. Score templates (major, minor, 7, maj7, m7, m7b5, dim, dim7, aug, sus4, sus2, 6, m6, 9, maj9, m9, 13, add9, 5) for every root: `inside / total - outside / total × 1.1 - missing × 0.28 + bias × 0.2 (+ 0.22 if the root is the bass)`, where a template note is missing if its weight is at most 6% of the total. Accept the best above 0.2. Add a slash bass when the bass is a chord tone other than the root carrying more than 20% of the weight.
4. Per bar, one chord if both halves agree (ignoring the slash), else two. Empty halves carry the previous chord; an empty bar is `N.C.`; trailing `N.C.` bars are dropped.
5. The file's first tempo becomes the project tempo (clamped 40 to 240) and repeats become 1.

Required result: exporting `C | Am | F | G7` played by keys and bass and reading it back gives `C | Am | F | G7` and the same tempo.

A dropped `.txt` file is read as a chart (new lines become bar lines). A dropped `.sideman` or `.json` file opens as a session.

---

## 16. Playback

### Scheduler

- The arrangement is flattened into a time-sorted list of events in seconds (`seconds = ticks × 60 / (tempo × 480)`), each with a callback.
- A timer every 25 ms schedules every event due within the next 160 ms at its exact audio-clock time. Looping wraps to the start; without loop, playback stops at the end.
- Reloading while playing (any edit) keeps the current position; if the length changed, the same fraction of the arrangement.
- Playing from a bar: click the ruler; playback starts at that bar.
- The position is read from the audio clock for the playhead; the playhead is drawn outside the UI framework every animation frame and the lane view auto-scrolls to follow it.
- Stop silences everything (and on MIDI outputs sends All Notes Off, sustain off and pitch bend centre on every used channel).

### Sampled preview (default)

A SoundFont synthesizer (spessasynth_lib in an AudioWorklet) plays the FluidR3Mono General MIDI bank (14.6 MB). It receives exactly the channel messages of the General MIDI profile for each part (full velocity range), so the expression, vibrato, bends and pedal are audible. Each track's preview volume and mute/solo is sent as CC7 = `sqrt(gain) × 118` on its channel. The bank loads on first play; if it is missing, the sketch synth is used and the user is told.

### Sketch synth (fallback)

A Web Audio synth that responds to velocity, the dynamics curve (gain and, for horns, a low-pass filter opening with breath), vibrato (an LFO at 5.6 Hz on pitch) and pitch bend:

- plucked strings (guitar, bass, piano, clavinet) by Karplus-Strong, brightness from velocity and type, with a sine sub for bass;
- electric pianos by two-operator FM with a bell partial;
- organ, string and pad types by an additive drawbar waveform;
- horns by a harmonic series shaped by two formants per instrument, with breath noise for reeds and flute, and attack shapes for legato, marcato and staccato;
- drums synthesised per GM note (sine-sweep kick, noise snare, filtered-noise hats with open-hat choke, toms, cymbals, hand percussion);
- a small convolution room, per-instrument pan positions, a compressor on the master.

### Live MIDI out

With a MIDI output chosen, playback also sends each track's messages, rendered through its own profile, timestamped to the same schedule, so external instruments play the band.

---

## 17. User interface

### Layout

```
+---------------------------------------------------------------------------------+
| ||| Session name        [Play][Loop][tempo bpm]   [Undo][Redo] [Randomize band] |
|                                                    [Drag MIDI] [File v] [Gear]  |  toolbar, 52 px
+---------------------------------------------------------------------------------+
| Chord progression                                status: bars, repeats, key     |
| [ Dm9 | G13 | Cmaj9 | A7#9                 ] [Bands] [Progressions]  Genre Key  |
| hint about the chart syntax                                          Repeats    |
|                                                                Swing  Energy    |  song bar
+-------------------------+---------------------------------------+---------------+
| Players  8              | 1 Dm9     2 G13     3 Cmaj9 ...       | Inspector     |
+-------------------------+---------------------------------------+               |
| Drums  Recorded: Soul   |  lane (notes, curves)                 | [swatch] Name |
| [dice][take][lock][M][S] [grip]                                  | type select   |
+-------------------------+---------------------------------------+ type note     |
| ... one row per player (73 px)                                  | Part|Feel|MIDI|
+-------------------------+---------------------------------------+ tab content   |
| [+ Add player]                                                  |               |
+-----------------------------------------------------------------+---------------+
```

- Grid: toolbar, song bar, then the workspace (track area and a 332 px inspector). Below 1080 px the inspector is 296 px and the song bar stacks; below 820 px the inspector moves under the tracks.
- Track headers (252 px) and the ruler stick while the lanes scroll horizontally. A bar is at least 104 px wide; lanes stretch to fill the window.

### Components and behaviour

**Toolbar**: an editable session name; Play / Stop (Space); Loop toggle; tempo box (40 to 240, arrow keys step); Undo / Redo; **Randomize band** (R), the one accent-coloured button; a **Drag MIDI** handle that drags the whole arrangement as one multi-track file; **File** menu (Save MIDI file, Save each part as its own file, Save session, Open session/MIDI/chart, New session); **Settings** popover (live MIDI output port, preview sound sampled or built-in, mute preview, appearance auto/dark/light, library counts and the dataset credit).

**Song bar**: the chord chart input (monospace, large) with a status line showing "N bars, played R times in <key>" or the first error in red; **Bands** popover (a box to name and save the current band, the user's bands with delete buttons, then all presets with descriptions; choosing one replaces the band and shows a toast); **Progressions** popover (starter progressions with their chart, which may change genre and tempo); Genre select grouped by family group, with the genre's description as a tooltip; Key select (Auto: detected key, or any of the 24 keys); Repeats; Swing and Energy sliders.

**Ruler**: bar numbers (the first bar of each chart pass emphasised) and chord symbols at changes; `N.C.` dimmed; click to play from that bar.

**Track row**: instrument name, a "Section" tag for section horns, the recipe name (click to open the Part tab); buttons New recipe (dice), New take (arrows), Lock, Mute, Solo, and a drag grip. Clicking selects the player. Dragging the lane or the grip drags that part as a MIDI file. Muted or soloed-out players are dimmed.

**Lane drawing** (canvas, 72 px):

- beat and bar grid lines;
- pitched notes as bars whose opacity follows velocity (0.3 to 1); dead notes as small outlines; muted notes half-height; falls with a small tail dropping away;
- drum lanes: one row per drum note used, hits as dots (bigger when loud);
- pitch bends as small ticks under the notes;
- the dynamics curve as a stepped line in a 14 px strip at the bottom; vibrato as a wavy line at the top where active;
- everything in the instrument's colour (defined in `src/ui/bits.tsx`): drums #8d97a6, percussion #a79c8a, bass #45b3a3, guitar #7db868, keys #6a9be0, trumpet #dcb04a, alto #dd7d8f, tenor #a98ddb, trombone #cf9160, bari #7f93e0, flute #b6c468.

**Inspector**, for the selected player:

- header: colour swatch, instrument name, note count, save this part as MIDI, remove player; the instrument type select and its description;
- **Part** tab: New recipe, New take, Save (take). For phrase-bank parts: "Phrases in this take" lists each bar's phrase with a swap button and the number of phrases available for that genre. Recipes that fit the genre, then recipes from other styles; the current one highlighted with its description and density. The user's saved takes for this instrument (apply, delete). A toggle to deal saved takes into Randomize.
- **Feel** tab: the type's articulations as chips, highlighted where the current take uses them; sliders for Complexity, Dynamics, Humanize, Expression (with an instrument-specific explanation); Octave (Down / Normal / Up); preview volume.
- **MIDI** tab: controller mapping preset and its description; channel; program; send program change; dynamics controllers (CC11, CC1, CC2, CC7 chips); softest and hardest velocity; vibrato as controller / pitch bend / aftertouch / off with CC number or depth in cents; send pitch bends; bend range and "tell the synth" (RPN); sustain pedal (keys); keyswitches with an editable note per articulation the type has, shown as note names. Drums show a note about the GM drum map instead.

**Overlays and states**: dropping a file anywhere shows a "Drop to load" overlay; toasts (bottom centre, 3.2 s) confirm saves, presets, loads and errors; empty states for no chords ("No chords yet"), no players ("The stage is empty") and no selection.

### Keyboard

| Key | Action |
| --- | --- |
| Space | play / stop (not while typing) |
| R | randomize band (not while typing) |
| Cmd/Ctrl+Z, Shift+Cmd/Ctrl+Z | undo / redo (text undo while typing) |
| Cmd/Ctrl+E | save MIDI file |
| Cmd/Ctrl+S, Cmd/Ctrl+O | save / open session |

In the desktop app the native menu owns the modifier shortcuts.

### Visual design

- Typeface Geist (interface) and Geist Mono (chart, numbers, note names).
- One accent colour: signal orange `#c4501b` (light) / `#f0763a` (dark); everything else cool neutrals. Track colours are data, not accents.
- Light and dark themes follow the system unless chosen. Main tokens (light / dark): background `#eceef1` / `#101113`; panel `#f7f8f9` / `#16171a`; raised `#fdfdfe` / `#1e2024`; sunken `#e4e7eb` / `#0b0c0e`; line `#d3d7dd` / `#2b2e34`; text `#16181c` / `#e8e9eb`; dim text `#535a65` / `#a2a7b0`; faint text `#7f8792` / `#6e737d`.
- Radii: tags 4 px, controls 6 px, floating panels 10 px; toggles and slider thumbs round.
- Motion is limited to popover and toast entrances, disabled under reduced-motion settings.

---

## 18. Persistence and files

- Local storage keys: `sideman.project.v1` (the current project, saved on every change), `sideman.takes.v1`, `sideman.bands.v1`, `sideman.settings.v1` (theme, loop, deal takes, mute preview, preview engine).
- A loaded project is validated (chart string, tracks with known instruments, profiles and params) and repaired: unknown recipe becomes the instrument's first; unknown type the first type; unknown genre `soul`; a missing plan seed takes the section seed.
- Session files (`.sideman`) are JSON: `{"app": "sideman", "version": 1, "project": {...}}`.
- Undo keeps 60 steps. Changes carrying the same coalescing key within 900 ms (dragging a slider, typing the chart or tempo) form one step.

---

## 19. Desktop shell

The reference build wraps the web app in Electron:

- Window 1440 × 900 (minimum 900 × 600), hidden-inset title bar on macOS, dark background while loading.
- Native menus: File (New, Open, Save Session, Export MIDI File, Export Each Part), Edit (Undo, Redo, clipboard), Band (Play / Stop, Randomize Band), View, Window.
- **Native file drag**: the renderer sends the MIDI bytes and file names; the shell writes them to a temporary folder and starts an operating-system drag with those files and an icon, so DAWs and Finder accept them. Browser builds fall back to a single-file `DownloadURL` drag.
- Save dialogs for one file, a folder picker for "each part", an open dialog, and opening `.sideman` files from Finder.
- Web MIDI permission is granted for live output. Navigation away from the app is blocked; external links open in the browser. A content security policy allows only local scripts (plus WebAssembly for the sound bank decoder).
- macOS builds: separate disk images for Apple Silicon (arm64) and Intel (x64), ad-hoc signed when no Apple certificate is configured.

---

## 20. Third-party material

| What | Use | Licence |
| --- | --- | --- |
| Groove MIDI Dataset v1.0.0 (Gillick, Roberts, Engel, Eck, Bamman, 2019) | recorded drummer | CC BY 4.0: credit must be shown (it is, in Settings and the README) |
| FluidR3Mono_GM.sf3 (Frank Wen, Michael Cowgill and others) | sampled preview | MIT |
| spessasynth_lib | SoundFont synthesizer | Apache-2.0 |
| Geist, Geist Mono | typefaces | SIL Open Font License 1.1 |
| Phosphor Icons | icons | MIT |

Projects reviewed and not used: MMA, Impro-Visor and JJazzLab (large style and lick libraries, but GPL-2 / LGPL-2.1, which would extend to the app); FiloBass and Filosax (research-only transcriptions that may not be redistributed). No openly licensed bass, guitar or horn performance data was found, so only the drums are recordings.

---

## 21. Implementing Sideman in Luna

I could not identify which "Luna" this is for: there is no skill or plugin by that name available to me. This section therefore separates what is portable from what depends on the host, and covers the most likely target, Universal Audio's LUNA recording system, separately. If your Luna is something else, the first four subsections still apply.

### 21.1 What carries over unchanged

Everything in `src/engine/` is plain TypeScript with no dependencies. It can run unchanged in any JavaScript environment, or be translated line by line into another language. To keep saved takes and sessions compatible across implementations:

- reproduce the random number generator and `fork` exactly (section 3), with unsigned 32-bit arithmetic;
- keep the order of random calls inside each generator;
- reuse `src/engine/data/groove.json` as is;
- keep recipe, type, genre and preset ids.

### 21.2 What the host must provide

| Concern | Reference app | What a new host needs |
| --- | --- | --- |
| Chart entry | text box, presets, MIDI drop | any text input; optional chord reading from a clip |
| Tempo and position | own transport | the host's tempo and playhead, if the host has one |
| Sound | sampled GM bank, sketch synth | the host's instruments, or a bundled sampler |
| Output | MIDI files, native drag, live MIDI | whatever the host accepts: clips on tracks, a MIDI stream, files |
| State | local storage, `.sideman` files | the host's project or plugin state (store the `Project` JSON) |
| Interface | React | any toolkit; section 17 describes the behaviour |

### 21.3 Recommended build order

1. Port or embed the engine. Pass the acceptance checks in section 23 before building any interface.
2. MIDI writer and file export (section 14).
3. A minimal interface: chart, genre, tempo, players with recipe and type, Randomize, lock, export.
4. Playback through the host's or a bundled sound source.
5. The inspector (Part, Feel, MIDI), phrase swaps, takes, band presets.
6. Drag and drop, chord reading from MIDI, live MIDI output.

### 21.4 Universal Audio LUNA

LUNA hosts Audio Unit (macOS) and VST3 plug-ins on its tracks ([Universal Audio: Using Insert Plug-Ins](https://help.uaudio.com/hc/en-us/articles/34498519722132-Using-Insert-Plug-Ins)), so Sideman can work with it in two ways:

- **Companion app (works today).** Run Sideman next to LUNA. Match the tempo, then drag parts from Sideman onto LUNA's MIDI or instrument tracks, or export each part to a folder and import them. For live playing, enable the IAC Driver in Audio MIDI Setup, choose it as Sideman's MIDI output and record it on LUNA instrument tracks set to listen on each part's channel. A useful next step is a "LUNA" export option that names, orders and channels the files to match a LUNA template session.
- **A plug-in inside LUNA.** Build Sideman as an Audio Unit / VST3 instrument (for example with JUCE in C++, porting the engine; or with a framework that hosts a web interface inside a plug-in, embedding the TypeScript engine). The plug-in follows LUNA's tempo and transport, plays the band through its own bundled sampler, stores the `Project` JSON in the plug-in state, and offers drag-out of MIDI clips from its window onto LUNA tracks. I could not confirm that LUNA passes MIDI generated by one plug-in to other tracks, so do not rely on that; check with Universal Audio before designing around it.

---

## 22. Recommended additions for the next version

In rough order of value:

1. **Song form**: sections (intro, verse, chorus, bridge, outro) with their own chord charts and energy, so parts build into choruses, drop out for verses and end properly. Generate count-ins, pickups into sections and a final hit or ritardando.
2. **Shared pocket**: extract the recorded drummer's micro-timing and accent profile per sixteenth and apply it to bass, guitar and keys, so the whole band sits in the same groove.
3. **More metres**: 3/4, 6/8 and 12/8 (blues, gospel, ballads), with their own rhythm cells and drum recordings where available.
4. **Library-specific articulation maps**: keyswitch and controller presets for common horn, guitar and bass libraries, so articulations land on the right samples without manual mapping.
5. **Per-bar locks and edits**: lock or hand-edit single bars, drag phrases from the phrase list onto other bars or players, and a small piano roll for touch-ups that survive re-rolls of other bars.
6. **Reharmonisation options**: tritone substitutions, passing diminished chords and approach chords for horn sections and comping, chosen by genre.
7. **Host sync**: follow an external MIDI clock or the host transport; tempo maps.
8. **Audio export**: render the preview to WAV for quick demos.
9. **Recorded bass, guitar and horn performances** if openly licensed data becomes available, following the recorded-drummer approach.
10. **Accessibility and onboarding**: keyboard navigation of lanes and the inspector, screen-reader labels for the piano roll, a first-run tour.

---

## 23. Acceptance checks

A port is correct when it passes the checks the reference test suite runs (`tests/engine.test.ts`):

- Chord parsing results in section 5; key detection results in section 6; chart slot rules (`C . . G` is 3 + 1 beats, `%` repeats, an unreadable chord holds the previous one and reports one error).
- Guitar voicing results in section 9.4.
- Generation is deterministic: the same project gives identical parts.
- Every recipe in one genre of each feel family, for every applicable instrument and (for horns) every type, produces notes that are in range (horns within the type-shifted range, bass at or below 67, all pitches 21 to 108), inside the arrangement, with valid velocities, controller values in 0..1 and bends within ±2; pitched players are silent through an `N.C.` bar; no note carries an articulation its type lacks.
- The same pitch never overlaps itself.
- Across all genres and starter progressions, the bass plays the chord's bass note within 300 ticks before or 200 after more than 85% of chord changes.
- Randomize keeps locked players identical and changes others; a new take changes notes but keeps the recipe; a new recipe changes the recipe.
- Horns on one section recipe play the same rhythm, and the second voice shares the lead's pitch class less than 30% of the time.
- MIDI export round-trips: format 1 with one track per player plus the conductor track, the right tempo, every track ending at the arrangement length, note counts and channels intact, chord markers present; single-part export is format 0. Each controller preset emits the controllers listed in Appendix E; the keyswitch preset emits extra notes; notes-only emits no controllers or bends.
- Reading chords back from an exported `C | Am | F | G7` gives the same chart and tempo.
- Recorded drummer: at least 2,500 groove bars and 600 fills; every recorded style plays at 70, 120 and 200 BPM with swing 0, 0.3 and 0.6, with kicks the bass can lock to; humanize 0 puts every hit on the sixteenth grid.
- Phrase bank: more than 40 rhythms and 1,500 phrases per feel family, more than 10,000 in all, no duplicate rhythms or ids; a bank lead and a bank answer never share a bar outside tutti bars, and in tutti bars they play the same phrase; a phrase swap changes only that bar.
- Every genre deals a valid band; the funk genre picks a recorded drummer most of the time.
- Every preset builds exactly its players with the given recipes and types, unique channels, notes for every player and a valid export; a saved band applies back unchanged.

---

## 24. Appendices: reference tables

The tables below are generated from the reference code, so every id, number and name matches it exactly.

## Appendix A. Genres

| id | Name | Group | Feel family | Tempo | Swing | Grid | Recorded-drummer styles (best first) | Favoured recipes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `funk` | Funk | Funk and soul | `funk` | 102 | 0.1 | 16ths | funk |  |
| `disco` | Disco | Funk and soul | `funk` | 118 | 0 | 16ths | dance, funk | `d.disco` `b.octaves` `g.funk16` `hs.stabs` `k.soul` |
| `soul` | Soul / R&B | Funk and soul | `soul` | 104 | 0 | 16ths | soul |  |
| `motown` | Motown | Funk and soul | `soul` | 114 | 0 | 16ths | soul, pop | `d.motown` `b.soul` `g.chops` `p.tamb` `hs.swell` `k.pop8` |
| `gospel` | Gospel | Funk and soul | `soul` | 96 | 0.2 | 16ths | gospel, soul | `k.soul` `k.organpad` `b.soul` `hs.swell` |
| `neosoul` | Neo-soul | Funk and soul | `neosoul` | 84 | 0.4 | 16ths | hiphop, soul |  |
| `hiphop` | Hip-hop / Boom bap | Funk and soul | `neosoul` | 90 | 0.3 | 16ths | hiphop | `d.laidback` `b.neosoul` `k.pad` `k.neosoul` `hs.answers` |
| `neworleans` | New Orleans second line | Funk and soul | `funk` | 100 | 0.35 | 16ths | neworleans | `hs.riff` `hs.answers` `hs.bank` `b.boogie` `k.boogie` |
| `fusion` | Jazz-funk / Fusion | Funk and soul | `funk` | 112 | 0.05 | 16ths | funk, jazz | `k.neosoul` `k.clav` `b.funk16` `h.banklead` `hs.soli` `g.muteline` |
| `dance` | Dance / House | Funk and soul | `funk` | 124 | 0 | 16ths | dance | `d.disco` `b.octaves` `k.soul` `k.pad` `p.shaker` |
| `pop` | Pop | Pop and rock | `pop` | 116 | 0 | 16ths | pop, rock |  |
| `rock` | Rock | Pop and rock | `rock` | 126 | 0 | 16ths | rock |  |
| `punk` | Punk | Pop and rock | `rock` | 172 | 0 | 16ths | punk, rock | `g.pm8` `g.power` `b.pump8` `d.drive` |
| `country` | Country | Pop and rock | `pop` | 108 | 0.15 | 8ths | country, pop | `g.boomchick` `g.travis` `b.rootfive` `k.pop8` `p.tamb` |
| `folk` | Folk / Singer-songwriter | Pop and rock | `pop` | 96 | 0 | 16ths | pop, country | `g.strum8` `g.travis` `g.arp` `b.rootfive` `b.ballad` `k.pad` `p.shaker` |
| `ballad` | Ballad | Pop and rock | `ballad` | 68 | 0 | 16ths | pop, soul, rock |  |
| `slowjam` | Slow jam | Pop and rock | `ballad` | 64 | 0.25 | 16ths | soul, hiphop | `k.neosoul` `b.neosoul` `g.ballad` `hs.pads` `h.long` |
| `jazz` | Jazz swing | Jazz and blues | `jazz` | 144 | 0.62 | 8ths | jazz |  |
| `bebop` | Bebop | Jazz and blues | `jazz` | 208 | 0.5 | 8ths | jazz | `b.walk` `k.jazzcomp` `h.lead` `h.banklead` `g.charleston` `d.swing` |
| `jazzballad` | Jazz ballad | Jazz and blues | `jazz` | 66 | 0.5 | 8ths | jazz | `b.twofeel` `k.neosoul` `g.ballad` `hs.guide` `h.long` `d.ballad` |
| `blues` | Blues shuffle | Jazz and blues | `blues` | 108 | 0.85 | 8ths | blues, jazz |  |
| `bossa` | Bossa nova | Latin and Caribbean | `bossa` | 132 | 0 | 16ths | latin |  |
| `latinjazz` | Latin jazz | Latin and Caribbean | `bossa` | 152 | 0 | 16ths | latin, afrocuban | `k.montuno` `p.latin` `b.bossa` `hs.riffharm` `h.banklead` |
| `salsa` | Salsa / Son | Latin and Caribbean | `bossa` | 176 | 0 | 16ths | afrocuban, latin | `b.tumbao` `k.montuno` `p.clave` `p.conga` `p.latin` `hs.stabs` `hs.hits` |
| `reggae` | Reggae | Latin and Caribbean | `reggae` | 76 | 0.3 | 16ths | reggae |  |
| `ska` | Ska | Latin and Caribbean | `reggae` | 150 | 0 | 16ths | reggae, punk | `g.skank` `k.skank` `hs.offbeats` `hs.riff` `d.steppers` `b.afrobeat` |
| `afrobeat` | Afrobeat | African | `afrobeat` | 112 | 0.08 | 16ths | afrobeat |  |
| `highlife` | Highlife | African | `afrobeat` | 126 | 0.05 | 16ths | highlife, afrobeat | `g.highlife` `hs.riffharm` `hs.bankharm` `b.afrobeat` `p.afrobell` `p.shaker` |

## Appendix B. Instruments and instrument types

### Drums (`drums`, family `drums`, default MIDI channel 10)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `kit` | Studio kit | 0 | 0 | sustain |  |  |
| `room` | Room kit | 8 | 0 | sustain |  |  |
| `power` | Power kit | 16 | 0 | sustain |  |  |
| `jazzkit` | Jazz kit | 32 | 0 | sustain |  |  |
| `brush` | Brush kit | 40 | 0 | sustain |  |  |
| `electro` | Drum machine | 25 | 0 | sustain |  |  |

### Percussion (`perc`, family `perc`, default MIDI channel 10)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `perc` | Hand percussion | 0 | 0 | sustain |  |  |

### Bass (`bass`, family `bass`, default MIDI channel 2)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `finger` | Electric, fingered | 33 | 0 | sustain, staccato, legato, ghost, slide |  | Round and even; slides into roots, hammer-ons, dead notes. |
| `pick` | Electric, picked | 34 | 0 | sustain, staccato, mute, ghost, slide | ghost 0.6, grace 0.5 | Harder attack, fewer ornaments, palm-muted drive. |
| `fretless` | Fretless | 35 | 0 | sustain, legato, slide, gliss, ghost | gliss 1.6, slide 1.8, vib 2 | Glides between notes and sings with vibrato on held tones. |
| `slap` | Slap | 36 | 0 | sustain, staccato, slap, pop, ghost, legato | ghost 1.6, slide 0.5 | Thumbed lows, popped highs, plenty of dead notes. |
| `upright` | Upright | 32 | 0 | sustain, legato, ghost, slide, gliss | gliss 0.8, slide 1.3, vib 0.6, ghost 1.2 | Woody and percussive; slides and the odd glissando. |
| `synth` | Synth bass | 38 | 0 | sustain, staccato, legato, gliss | ghost 0, slide 0, grace 0, gliss 1.2, vib 0 | Machine-tight with portamento between legato notes. |
| `fivestring` | Five-string | 33 | -5 | sustain, staccato, legato, ghost, slide |  | Reaches down to low B for deeper roots. |

### Guitar (`guitar`, family `guitar`, default MIDI channel 3)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `clean` | Electric, clean | 27 | 0 | sustain, staccato, legato, mute, ghost, slide, bend |  | Chops, scratches and stabs that slide in. |
| `jazz` | Electric, hollow-body | 26 | 0 | sustain, staccato, legato, slide | bend 0, slide 0.7 | Warm and plain: no bends, soft attack. |
| `muted` | Electric, muted | 28 | 0 | sustain, staccato, mute, ghost, legato | bend 0.3 | Palm on the bridge throughout. |
| `overdrive` | Overdriven | 29 | 0 | sustain, staccato, legato, mute, ghost, slide, bend | bend 1.6, vib 1.4, slide 1.2 | Bends up into notes, wide vibrato, palm mutes. |
| `lead` | Distorted lead | 30 | 0 | sustain, staccato, legato, mute, ghost, slide, bend | bend 2.2, vib 1.8, slide 1.4 | Singing bends and heavy vibrato on every long note. |
| `slideguitar` | Slide guitar | 27 | 0 | sustain, legato, gliss, slide | gliss 2.4, vib 1.8, bend 0 | Glides from note to note with a bottleneck shimmer. |
| `steel` | Acoustic, steel | 25 | 0 | sustain, staccato, legato, mute, ghost, slide | bend 0.3 | Full strums, ringing strings. |
| `twelve` | Acoustic, twelve-string | 25 | 0 | sustain, staccato, mute, ghost | bend 0 | The lower courses are doubled an octave up. |
| `nylon` | Acoustic, nylon | 24 | 0 | sustain, staccato, legato, slide | bend 0, slide 0.6 | Fingerstyle, soft rolled chords. |

### Keys (`keys`, family `keys`, default MIDI channel 4)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `grand` | Grand piano | 0 | 0 | sustain, staccato, ghost |  |  |
| `upright` | Upright piano | 1 | 0 | sustain, staccato, ghost |  |  |
| `rhodes` | Electric piano (tine) | 4 | 0 | sustain, staccato, ghost |  |  |
| `wurli` | Electric piano (reed) | 5 | 0 | sustain, staccato, ghost |  |  |
| `clav` | Clavinet | 7 | 0 | sustain, staccato, ghost, mute |  |  |
| `organ` | Drawbar organ | 16 | 0 | sustain, staccato |  |  |
| `rockorgan` | Rock organ | 18 | 0 | sustain, staccato |  |  |
| `vibes` | Vibraphone | 11 | 0 | sustain, staccato |  |  |
| `strings` | String ensemble | 48 | 0 | sustain, staccato, legato |  |  |
| `pad` | Warm synth pad | 89 | 0 | sustain |  |  |

### Trumpet (`trumpet`, family `horn`, default MIDI channel 5)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `open` | Open | 56 | 0 | sustain, staccato, marcato, legato, fall, doit, shake, bend | doit 0.6, shake 0.6, bend 1 | Bright and direct: falls, doits and the odd shake. |
| `leadtp` | Lead (high and hot) | 56 | 4 | sustain, staccato, marcato, legato, fall, doit, shake, bend | doit 1.6, shake 1.8, fall 1.4, vib 1.2 | Sits a third higher and shakes its long notes. |
| `muted` | Harmon mute | 59 | 0 | sustain, staccato, legato, bend | fall 0.3, vib 0.5, scoop 1.3 | Thin and intimate; scoops but no shakes or falls. |
| `cup` | Cup mute | 59 | 0 | sustain, staccato, marcato, legato, fall | fall 0.7, vib 0.8 | Softened section sound. |
| `flugel` | Flugelhorn | 56 | -3 | sustain, legato, staccato, bend | fall 0.2, vib 1.5, scoop 0.8 | Dark and round, long legato lines, deep vibrato. |

### Alto Sax (`alto`, family `horn`, default MIDI channel 6)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `alto` | Alto | 65 | 0 | sustain, staccato, marcato, legato, fall, bend, growl, subtone | bend 1, growl 0.5, subtone 0.4 | Singing and agile: scoops, bends and falls. |
| `altogrowl` | Alto, R&B growl | 65 | 0 | sustain, staccato, marcato, legato, fall, bend, growl, subtone | growl 2, fall 1.4, scoop 1.5, bend 1.5 | Growls on the loud notes and bends hard. |
| `soprano` | Soprano | 64 | 7 | sustain, staccato, legato, bend, fall | vib 1.3, growl 0, subtone 0 | A fifth higher, pure with fast vibrato. |

### Tenor Sax (`tenor`, family `horn`, default MIDI channel 7)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `tenor` | Tenor | 66 | 0 | sustain, staccato, marcato, legato, fall, bend, growl, subtone | bend 1, growl 0.5, subtone 0.8 | Full-voiced with breathy low notes. |
| `tenorbreathy` | Tenor, breathy ballad | 66 | 0 | sustain, legato, subtone, bend, staccato, fall | subtone 2.4, vib 1.6, fall 0.3, growl 0, bend 0.8 | Subtone throughout the low register, slow wide vibrato. |
| `tenorhonk` | Tenor, rock and roll | 66 | 0 | sustain, staccato, marcato, legato, fall, bend, growl, subtone | growl 2.4, fall 1.6, scoop 1.6, subtone 0 | Honks, growls and falls off every phrase. |

### Trombone (`trombone`, family `horn`, default MIDI channel 8)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `trombone` | Tenor trombone | 57 | 0 | sustain, staccato, marcato, legato, fall, gliss, doit | gliss 1, doit 0.4 | Slides between close notes; falls on phrase ends. |
| `basstrombone` | Bass trombone | 57 | -7 | sustain, staccato, marcato, legato, fall, gliss | gliss 0.6, vib 0.5 | A fifth lower, anchoring the section. |
| `plunger` | Trombone, plunger | 57 | 0 | sustain, staccato, legato, gliss, growl, bend, fall | gliss 1.8, growl 1.5, scoop 1.8, fall 0.6, bend 1 | Talking glissandi and growls. |

### Bari Sax (`bari`, family `horn`, default MIDI channel 9)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `bari` | Baritone | 67 | 0 | sustain, staccato, marcato, legato, fall, bend, growl, subtone | growl 1, subtone 0.6, bend 0.7 | Gruff low reed; honks on the accents. |

### Flute (`flute`, family `horn`, default MIDI channel 11)

| Type id | Name | GM program (0-based) | Range shift | Articulations | Trait overrides | Character |
| --- | --- | --- | --- | --- | --- | --- |
| `flute` | Concert flute | 73 | 0 | sustain, staccato, legato, bend, fall | fall 0.4, vib 1.5, scoop 0.5 | Light and quick with a shimmer on held notes. |
| `piccolo` | Piccolo | 72 | 12 | sustain, staccato, legato | fall 0.2, vib 1 | An octave higher. |

Neutral trait values (used unless a type overrides them): `scoop` 1, `fall` 1, `doit` 0, `shake` 0, `gliss` 0, `vib` 1, `growl` 0, `subtone` 0, `slide` 1, `ghost` 1, `bend` 0, `grace` 1.

## Appendix C. Part recipes

### Drums (32)

| id | Name | Feel families | Density | Role | Suggested type | Description |
| --- | --- | --- | --- | --- | --- | --- |
| `dl.funk` | Recorded: Funk | funk, neosoul, afrobeat, soul | busy | groove (recorded) |  | A real drummer's funk playing: 360 recorded bars and 107 fills to draw from, with their own timing and touch. |
| `dl.soul` | Recorded: Soul | soul, neosoul, pop, ballad, funk | medium | groove (recorded) |  | A real drummer's soul playing: 236 recorded bars and 35 fills to draw from, with their own timing and touch. |
| `dl.rock` | Recorded: Rock | rock, pop, blues, ballad | medium | groove (recorded) |  | A real drummer's rock playing: 440 recorded bars and 130 fills to draw from, with their own timing and touch. |
| `dl.pop` | Recorded: Pop | pop, ballad, soul, rock | medium | groove (recorded) |  | A real drummer's pop playing: 112 recorded bars and 12 fills to draw from, with their own timing and touch. |
| `dl.jazz` | Recorded: Jazz | jazz, blues | medium | groove (recorded) |  | A real drummer's jazz playing: 320 recorded bars and 51 fills to draw from, with their own timing and touch. |
| `dl.hiphop` | Recorded: Hip-hop | neosoul, funk, soul | medium | groove (recorded) |  | A real drummer's hip-hop playing: 240 recorded bars and 61 fills to draw from, with their own timing and touch. |
| `dl.latin` | Recorded: Latin | bossa | medium | groove (recorded) |  | A real drummer's latin playing: 280 recorded bars and 46 fills to draw from, with their own timing and touch. |
| `dl.afrocuban` | Recorded: Afro-Cuban | bossa, afrobeat | busy | groove (recorded) |  | A real drummer's afro-cuban playing: 84 recorded bars and 53 fills to draw from, with their own timing and touch. |
| `dl.afrobeat` | Recorded: Afrobeat | afrobeat, funk | busy | groove (recorded) |  | A real drummer's afrobeat playing: 156 recorded bars to draw from, with their own timing and touch. |
| `dl.highlife` | Recorded: Highlife | afrobeat | medium | groove (recorded) |  | A real drummer's highlife playing: 24 recorded bars to draw from, with their own timing and touch. |
| `dl.neworleans` | Recorded: New Orleans | funk, blues, jazz, soul | busy | groove (recorded) |  | A real drummer's new orleans playing: 152 recorded bars and 40 fills to draw from, with their own timing and touch. |
| `dl.reggae` | Recorded: Reggae | reggae | medium | groove (recorded) |  | A real drummer's reggae playing: 48 recorded bars and 16 fills to draw from, with their own timing and touch. |
| `dl.blues` | Recorded: Blues | blues | medium | groove (recorded) |  | A real drummer's blues playing: 16 recorded bars to draw from, with their own timing and touch. |
| `dl.gospel` | Recorded: Gospel | soul | medium | groove (recorded) |  | A real drummer's gospel playing: 12 recorded bars and 17 fills to draw from, with their own timing and touch. |
| `dl.country` | Recorded: Country | pop, rock | medium | groove (recorded) |  | A real drummer's country playing: 24 recorded bars and 27 fills to draw from, with their own timing and touch. |
| `dl.punk` | Recorded: Punk | rock | busy | groove (recorded) |  | A real drummer's punk playing: 40 recorded bars and 51 fills to draw from, with their own timing and touch. |
| `dl.dance` | Recorded: Dance | funk, pop | medium | groove (recorded) |  | A real drummer's dance playing: 84 recorded bars to draw from, with their own timing and touch. |
| `d.straight8` | Straight Eight | pop, rock, soul, ballad, blues | medium | groove |  | Kick on 1 and 3, backbeat snare, eighth-note hats. |
| `d.drive` | Driving Rock | rock, pop | busy | groove |  | Pushed kick on the off-beats with hard accents. |
| `d.pocket16` | Pocket Sixteenths | funk, neosoul, afrobeat | busy | groove |  | Two-handed sixteenth hats with ghosted snare and a syncopated kick. |
| `d.syncfunk` | Syncopated Funk | funk, soul, afrobeat | medium | groove |  | Eighth hats, displaced kicks, snare ghosts around the backbeat. |
| `d.motown` | Four on the Snare | soul, pop | medium | groove |  | Snare on every beat with tambourine, classic soul drive. |
| `d.disco` | Four on the Floor | funk, pop, soul, afrobeat | medium | groove |  | Kick on every beat with open hats on the off-beats. |
| `d.swing` | Swing Ride | jazz | medium | groove |  | Spang-a-lang ride, hat on 2 and 4, feathered kick, snare comping. |
| `d.shuffle` | Shuffle | blues, jazz | medium | groove |  | Swung eighths on the hat with shuffled snare ghosts. |
| `d.bossa` | Bossa Nova | bossa | medium | groove |  | Cross-stick clave over a steady eighth-note hat and surdo-style kick. |
| `d.onedrop` | One Drop | reggae | sparse | groove |  | Kick and cross-stick together on beat 3; nothing on the one. |
| `d.steppers` | Steppers | reggae, afrobeat | medium | groove |  | Four-to-the-floor reggae with the stick on 3. |
| `d.ballad` | Ballad Cross-stick | ballad, neosoul, soul, bossa | sparse | groove |  | Soft hats, side stick on 2 and 4, sparse kick. |
| `d.halftime` | Half-time | rock, ballad, neosoul, pop, blues | sparse | groove |  | Snare on 3 for a wide, heavy feel. |
| `d.laidback` | Laid-back Pocket | neosoul, soul, funk | medium | groove |  | Lazy backbeat that sits behind the click, broken hat pattern. |
| `d.afrobeat` | Afrobeat Kit | afrobeat, funk | busy | groove |  | Rolling hats with a conversational kick and snare. |

### Perc (9)

| id | Name | Feel families | Density | Role | Suggested type | Description |
| --- | --- | --- | --- | --- | --- | --- |
| `p.shaker` | Shaker Sixteenths | all | medium | groove |  | Steady shaker with a natural forward-back accent. |
| `p.tamb` | Tambourine Backbeat | soul, pop, rock, funk, blues, ballad | sparse | groove |  | Tambourine on 2 and 4 with the odd pickup. |
| `p.tamb16` | Tambourine Drive | soul, pop, funk, rock | busy | groove |  | Driving sixteenths accented on the backbeat. |
| `p.conga` | Conga Tumbao | bossa, funk, soul, afrobeat, neosoul, pop, reggae, jazz | medium | groove |  | Heel-toe ghost strokes, a slap on 2 and open tones on 4. |
| `p.clave` | Son Clave 3-2 | bossa, afrobeat, funk | sparse | groove |  | The two-bar clave that glues Latin grooves together. |
| `p.cowbell` | Cowbell Quarters | funk, rock, afrobeat, pop | sparse | groove |  | Quarter-note bell, accented on the beat. |
| `p.afrobell` | Bell and Shaker | afrobeat, bossa, funk, reggae | busy | groove |  | Agogo bell pattern over cabasa sixteenths. |
| `p.latin` | Latin Set | bossa, afrobeat, funk, neosoul | busy | groove |  | Congas, shaker and clave together. |
| `p.bongos` | Bongo Martillo | bossa, afrobeat, neosoul, reggae, ballad, jazz | medium | groove |  | The steady eighth-note martillo with an open low tone on 4. |

### Bass (18)

| id | Name | Feel families | Density | Role | Suggested type | Description |
| --- | --- | --- | --- | --- | --- | --- |
| `b.kicklock` | Kick Lock | funk, soul, pop, rock, neosoul, afrobeat, ballad | medium | groove |  | Follows the kick drum hit for hit, with approach notes into each change. |
| `b.bank` | Phrase bank: Bass lines | funk, soul, pop, rock, neosoul, afrobeat, reggae, bossa, ballad, blues, jazz | medium | groove (bank) |  | Dealt bar by bar from the phrase bank: a rhythm cell combined with a way of moving through the chord. Swap any bar you do not like. |
| `b.tumbao` | Tumbao | bossa, afrobeat | medium | groove |  | The anticipated son bass: fifth on the and of two, next root on four, held across the bar line. |
| `b.pump8` | Pumping Eighths | rock, pop | medium | groove | pick | Driving root eighths with fifths and run-ups at phrase ends. |
| `b.rootfive` | Root and Fifth | pop, ballad, reggae, soul, blues | sparse | groove |  | Two-beat root and fifth with a pickup now and then. |
| `b.soul` | Syncopated Soul | soul, pop, funk, neosoul | medium | groove |  | Dotted figures that push across the bar line, chord tones and chromatic approaches. |
| `b.funk16` | Sixteenth Funk | funk, afrobeat, neosoul | busy | groove |  | Short stabbing roots, octave jumps and dead notes on the sixteenth grid. |
| `b.slap` | Slap and Pop | funk | busy | groove | slap | Thumbed roots answered by popped octaves. |
| `b.octaves` | Octave Bounce | funk, pop, soul, afrobeat | medium | groove |  | Root and octave eighths, the disco engine. |
| `b.walk` | Walking Four | jazz, blues | medium | groove | upright | Quarter-note walking line: roots on the changes, chord and scale tones between, chromatic approaches. |
| `b.twofeel` | Two-feel | jazz, bossa, ballad | sparse | groove | upright | Half notes on root and fifth with the occasional pickup. |
| `b.bossa` | Bossa Root-Fifth | bossa | medium | groove | upright | Dotted quarter and eighth, the surdo pattern on root and fifth. |
| `b.reggae` | Dub Line | reggae | medium | groove |  | Heavy, round and melodic, leaving the downbeat open as often as not. |
| `b.ballad` | Long Tones | ballad, neosoul, soul, pop, bossa | sparse | groove |  | Whole and half notes with gentle lead-ins. |
| `b.neosoul` | Behind the Beat | neosoul, soul, funk | medium | groove |  | Lazy placement, slides into roots and space between phrases. |
| `b.afrobeat` | Ostinato | afrobeat, funk, reggae | medium | groove |  | A short interlocking figure repeated with hypnotic consistency. |
| `b.boogie` | Boogie Line | blues, rock, jazz | medium | groove |  | Root, third, fifth, sixth and back: the shuffle walk-up. |
| `b.rocksync` | Push and Drive | rock, pop, blues | medium | groove | pick | Eighths with pushed anticipations into the changes. |

### Guitar (21)

| id | Name | Feel families | Density | Role | Suggested type | Description |
| --- | --- | --- | --- | --- | --- | --- |
| `g.strum8` | Campfire Strum | pop, rock, ballad, soul, reggae | medium | rhythm | steel | Down, down-up, up-down-up on full open chords. |
| `g.bank` | Phrase bank: Comping | funk, soul, pop, rock, neosoul, afrobeat, reggae, bossa, jazz, blues, ballad | medium | rhythm (bank) | clean | Comping figures dealt from the phrase bank. Every other bar joins the band on its shared accents; the bars between stay out of their way. |
| `g.banklead` | Phrase bank: Lead lines | funk, soul, pop, rock, neosoul, afrobeat, reggae, bossa, jazz, blues, ballad | busy | line (bank) | overdrive | Lead phrases from the bank. Speaks in the bars the band plan gives to the lead, and joins the tutti bars. |
| `g.bankanswer` | Phrase bank: Answers | funk, soul, pop, rock, neosoul, afrobeat, reggae, bossa, jazz, blues, ballad | sparse | line (bank) | clean | Replies from the bank in the bars a lead player leaves open. |
| `g.bankriff` | Phrase bank: Riffs | funk, afrobeat, rock, soul, reggae, pop, blues, neosoul | medium | line (bank) | muted | A two-bar riff built from two bank phrases, with a tag to close each four bars. |
| `g.strum16` | Sixteenth Strum | pop, rock, soul, funk, afrobeat | busy | rhythm | steel | Constant hand motion with muted scratches between the chords. |
| `g.ballad` | Slow Rolled Chords | ballad, neosoul, bossa, soul, jazz | sparse | pad | nylon | One unhurried strum per chord, strings rolled from bass to treble. |
| `g.arp` | Arpeggio Eighths | ballad, pop, rock, soul, neosoul | medium | rhythm | clean | Broken chords across the strings, left ringing. |
| `g.travis` | Travis Picking | pop, ballad, blues, rock | busy | rhythm | steel | Alternating thumb bass with syncopated finger notes on top. |
| `g.funk16` | Scratch Sixteenths | funk, afrobeat, neosoul, soul | busy | rhythm | clean | Tight upper-string chord stabs inside a stream of muted scratches. |
| `g.chops` | Backbeat Chops | soul, pop, funk, reggae, blues, neosoul | sparse | rhythm | clean | Short chord chops on 2 and 4, sliding in from a fret below. |
| `g.skank` | Off-beat Skank | reggae, afrobeat | medium | rhythm | clean | Clipped upstrokes on every off-beat. |
| `g.pm8` | Palm-mute Drive | rock, pop | medium | rhythm | overdrive | Chugging muted eighths on power chords, opened up for the accents. |
| `g.power` | Power Chords | rock | sparse | pad | overdrive | Big sustained fifths with pushed re-strikes. |
| `g.four` | Four to the Bar | jazz, blues | medium | rhythm | jazz | Three-note shell voicings on every beat, leaning on 2 and 4. |
| `g.charleston` | Charleston Comp | jazz, blues, bossa | sparse | rhythm | jazz | Sparse syncopated stabs that anticipate the changes. |
| `g.bossa` | Bossa Fingerstyle | bossa, jazz | medium | rhythm | nylon | Thumb on the bass strings against plucked chords in the classic two-bar pattern. |
| `g.highlife` | Highlife Picking | afrobeat, reggae, pop, soul | busy | rhythm | clean | Bright interlocking arpeggios on the top three strings. |
| `g.muteline` | Muted Single-note Riff | funk, afrobeat, neosoul, soul, pop | medium | line | muted | A percussive pentatonic riff that follows the chords. |
| `g.answers` | Answer Licks | blues, soul, rock, funk, neosoul, reggae | sparse | line | clean | Open, singing licks in every second bar, leaving room for the band. |
| `g.boomchick` | Boom-chick | pop, blues, reggae, ballad | medium | rhythm | steel | Bass note on the beat, chord on the off-beat, alternating bass. |

### Keys (16)

| id | Name | Feel families | Density | Role | Suggested type | Description |
| --- | --- | --- | --- | --- | --- | --- |
| `k.bank` | Phrase bank: Comping | funk, soul, pop, rock, neosoul, afrobeat, reggae, bossa, jazz, blues, ballad | medium | rhythm (bank) |  | Chord figures dealt from the phrase bank. Trades the band accents with the guitar bar by bar so the two interlock. |
| `k.pop8` | Pop Eighths | pop, rock, soul | medium | rhythm | grand | Pulsing right-hand chords over left-hand octaves. |
| `k.ballad` | Ballad Arpeggios | ballad, pop, soul, neosoul | medium | rhythm | grand | Rolling left-hand tenths under held chords, full sustain pedal. |
| `k.pad` | Held Chords | all | sparse | pad | rhodes | One voice-led chord per change, gently rolled. |
| `k.jazzcomp` | Rootless Comping | jazz, blues, bossa | medium | rhythm | grand | Rootless left-hand voicings in conversational, anticipated rhythms. |
| `k.clav` | Clav Sixteenths | funk, afrobeat | busy | rhythm | clav | Percussive two-handed stabs with ghosted notes between. |
| `k.soul` | Soul Stabs | soul, funk, neosoul, pop, reggae, afrobeat | medium | rhythm | wurli | Syncopated chord pushes with crushed grace notes. |
| `k.neosoul` | Lush Rhodes | neosoul, soul, ballad, jazz | sparse | pad | rhodes | Wide extended voicings, rolled and placed late. |
| `k.organpad` | Organ Swells | soul, rock, blues, reggae, ballad, funk, pop, afrobeat | sparse | pad | organ | Sustained drawbar chords that breathe with the expression pedal. |
| `k.bubble` | Organ Bubble | reggae | busy | rhythm | organ | The reggae shuffle: soft-loud-soft sixteenths around every off-beat. |
| `k.skank` | Piano Skank | reggae, afrobeat | medium | rhythm | grand | Bright off-beat chords locked with the guitar. |
| `k.montuno` | Montuno | bossa, afrobeat, funk | busy | rhythm | grand | Octaves answered by inner chord tones in the two-bar Latin figure. |
| `k.bossa` | Bossa Comp | bossa, jazz | medium | rhythm | rhodes | Soft rootless chords on the bossa clave. |
| `k.rock8` | Hammered Eighths | rock, pop, blues | busy | rhythm | grand | Straight driving chords, both hands. |
| `k.boogie` | Boogie Left Hand | blues, jazz, rock | busy | rhythm | grand | Walking left-hand figure with right-hand chord jabs. |
| `k.arp16` | Broken Chords | ballad, pop, neosoul, bossa | busy | rhythm | rhodes | Flowing right-hand arpeggios up and down the voicing. |

### Horn (21)

| id | Name | Feel families | Density | Role | Suggested type | Description |
| --- | --- | --- | --- | --- | --- | --- |
| `hs.stabs` | Section: Punch Stabs | funk, soul, pop, rock, jazz, afrobeat, blues, neosoul, bossa | medium | rhythm (section) |  | Tight voiced hits on a syncopated figure, with a long fall-off note to close each phrase. |
| `hs.pads` | Section: Warm Pads | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | sparse | pad (section) |  | Sustained open voicings that swell and fade, re-breathing every two bars. |
| `hs.swell` | Section: Swell and Hit | funk, soul, pop, rock, afrobeat, neosoul, blues, jazz | sparse | rhythm (section) |  | A forte-piano crescendo through the bar that lands as a hit on the next downbeat. |
| `hs.riff` | Section: Unison Riff | funk, afrobeat, soul, blues, rock, reggae, neosoul, pop | busy | line (section) |  | Everyone on one pentatonic riff in octaves, re-fitted to each chord. |
| `hs.riffharm` | Section: Harmonised Riff | funk, afrobeat, soul, blues, jazz, pop, bossa | busy | line (section) |  | The riff voiced in close harmony under the lead. |
| `hs.answers` | Section: Call and Answer | funk, soul, blues, afrobeat, reggae, rock, pop, neosoul, jazz | sparse | line (section) |  | The section stays out for a bar, then answers in the next. |
| `hs.offbeats` | Section: Off-beat Pulses | reggae, afrobeat, pop | medium | rhythm (section) |  | Short voiced notes on every off-beat. |
| `hs.guide` | Section: Guide-tone Lines | jazz, bossa, ballad, neosoul, soul, pop | sparse | pad (section) |  | Slow lines trading thirds and sevenths, moving by step through the changes. |
| `hs.soli` | Section: Soli | jazz, funk, soul, blues, bossa, afrobeat | busy | line (section) |  | An improvised line with the whole section harmonised underneath. |
| `hs.hits` | Section: Band Hits | funk, soul, pop, rock, jazz, bossa, afrobeat, blues, neosoul, reggae | medium | rhythm (section) |  | The section lands on the accent figure the whole band shares, so horns, guitar and keys punch together. |
| `hs.bank` | Section: Phrase bank riffs | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | busy | line (section) (bank) |  | A riff built from bank phrases, played by the whole section in octaves. Swap any bar. |
| `hs.bankharm` | Section: Phrase bank, harmonised | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | busy | line (section) (bank) |  | Bank phrases voiced in close harmony under the lead horn. |
| `hs.bankanswer` | Section: Phrase bank answers | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | sparse | line (section) (bank) |  | The section replies in the bars the band plan leaves for answers, and joins the tutti bars. |
| `h.banklead` | Solo: Phrase bank lead | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | busy | line (bank) |  | Lead phrases dealt from the bank: statement, variation, contrast, tag. Speaks in the lead bars of the band plan. |
| `h.bankanswer` | Solo: Phrase bank answers | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | sparse | line (bank) |  | Replies from the bank in the bars a lead player leaves open. |
| `h.bankfills` | Solo: Phrase bank fills | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | sparse | line (bank) |  | Pickup phrases from the bank in the gaps. |
| `h.lead` | Solo: Lead Line | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | busy | line |  | Improvised phrases built from a motif: statement, repeat, contrast, cadence. |
| `h.blues` | Solo: Blues Licks | blues, funk, soul, rock, jazz, neosoul, reggae | busy | line |  | Blues-scale phrases that lean on blue notes and land on chord tones. |
| `h.fills` | Solo: Fills | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | sparse | line |  | Short pickups in the gaps at the end of every other bar. |
| `h.answer` | Solo: Answer Phrases | funk, soul, pop, rock, jazz, bossa, reggae, ballad, neosoul, afrobeat, blues | medium | line |  | Rests for the first half of each phrase, then replies. |
| `h.long` | Solo: Long Tones | ballad, bossa, jazz, neosoul, soul, pop, reggae | sparse | pad |  | A slow counter-melody with late vibrato and shaped dynamics. |

## Appendix D. Band presets

| id | Name | Genre | Energy | Players (instrument/type: recipe) |
| --- | --- | --- | --- | --- |
| `funk-band` | Tight funk band | funk | (keep) | drums/kit: `dl.funk`; bass/finger: `b.funk16`; guitar/clean: `g.funk16`; keys/clav: `k.clav`; trumpet/open: `hs.stabs`; alto/alto: `hs.stabs`; tenor/tenor: `hs.stabs`; trombone/trombone: `hs.stabs` |
| `disco-floor` | Disco floor | disco | (keep) | drums/kit: `d.disco`; perc/perc: `p.tamb16`; bass/finger: `b.octaves`; guitar/clean: `g.funk16`; keys/strings: `k.pad`; keys/rhodes: `k.soul`; trumpet/open: `hs.swell`; alto/alto: `hs.swell`; trombone/trombone: `hs.swell` |
| `soul-revue` | Soul revue | soul | (keep) | drums/kit: `dl.soul`; bass/finger: `b.soul`; guitar/clean: `g.chops`; keys/organ: `k.organpad`; trumpet/open: `hs.stabs`; tenor/tenorhonk: `hs.stabs`; bari/bari: `hs.stabs` |
| `motown-revue` | Motown house band | motown | (keep) | drums/kit: `d.motown`; perc/perc: `p.tamb`; bass/finger: `b.soul`; guitar/clean: `g.chops`; keys/grand: `k.pop8`; trumpet/open: `hs.swell`; tenor/tenor: `hs.swell`; bari/bari: `hs.swell` |
| `gospel-band` | Sunday gospel band | gospel | (keep) | drums/kit: `dl.gospel`; bass/fivestring: `b.soul`; keys/organ: `k.organpad`; keys/grand: `k.soul`; guitar/clean: `g.chops`; perc/perc: `p.tamb` |
| `neosoul-quartet` | Neo-soul quartet | neosoul | (keep) | drums/kit: `dl.hiphop`; bass/fivestring: `b.neosoul`; keys/rhodes: `k.neosoul`; guitar/clean: `g.answers`; trumpet/flugel: `h.long` |
| `boom-bap` | Boom-bap trio | hiphop | (keep) | drums/electro: `dl.hiphop`; bass/synth: `b.neosoul`; keys/rhodes: `k.pad`; trumpet/muted: `h.bankfills` |
| `second-line` | Second line brass band | neworleans | (keep) | drums/kit: `dl.neworleans`; bass/upright: `b.boogie`; trumpet/open: `hs.bank`; alto/alto: `hs.bank`; tenor/tenorhonk: `hs.bank`; trombone/plunger: `hs.bank`; bari/bari: `hs.bank` |
| `fusion-group` | Fusion group | fusion | (keep) | drums/kit: `dl.funk`; bass/fretless: `b.funk16`; keys/rhodes: `k.neosoul`; guitar/muted: `g.muteline`; tenor/tenor: `h.banklead` |
| `pop-four` | Pop four-piece | pop | (keep) | drums/kit: `dl.pop`; bass/pick: `b.kicklock`; guitar/steel: `g.strum8`; keys/grand: `k.pop8` |
| `rock-band` | Rock band | rock | (keep) | drums/power: `dl.rock`; bass/pick: `b.pump8`; guitar/overdrive: `g.pm8`; guitar/lead: `g.banklead`; keys/rockorgan: `k.organpad` |
| `punk-trio` | Punk trio | punk | 0.9 | drums/power: `dl.punk`; bass/pick: `b.pump8`; guitar/overdrive: `g.power` |
| `country-band` | Country band | country | (keep) | drums/kit: `dl.country`; bass/finger: `b.rootfive`; guitar/steel: `g.boomchick`; guitar/slideguitar: `g.bankanswer`; keys/upright: `k.pop8` |
| `coffee-house` | Coffee-house set | folk | 0.4 | guitar/steel: `g.travis`; bass/upright: `b.ballad`; perc/perc: `p.shaker`; flute/flute: `h.long` |
| `ballad-ensemble` | Ballad ensemble | ballad | 0.4 | drums/kit: `d.ballad`; bass/finger: `b.ballad`; keys/grand: `k.ballad`; keys/strings: `k.pad`; guitar/clean: `g.arp`; tenor/tenorbreathy: `h.long` |
| `jazz-quintet` | Jazz quintet | jazz | (keep) | drums/jazzkit: `dl.jazz`; bass/upright: `b.walk`; keys/grand: `k.jazzcomp`; trumpet/open: `h.banklead`; tenor/tenor: `h.bankanswer` |
| `bebop-quartet` | Bebop quartet | bebop | (keep) | drums/jazzkit: `d.swing`; bass/upright: `b.walk`; keys/grand: `k.jazzcomp`; alto/alto: `h.lead` |
| `late-night` | Late-night trio and tenor | jazzballad | 0.35 | drums/brush: `d.ballad`; bass/upright: `b.twofeel`; keys/grand: `k.neosoul`; tenor/tenorbreathy: `h.long` |
| `big-band` | Big band | jazz | 0.75 | drums/jazzkit: `dl.jazz`; bass/upright: `b.walk`; guitar/jazz: `g.four`; keys/grand: `k.jazzcomp`; trumpet/leadtp: `hs.stabs`; trumpet/open: `hs.stabs`; alto/alto: `hs.stabs`; alto/alto: `hs.stabs`; tenor/tenor: `hs.stabs`; trombone/trombone: `hs.stabs`; trombone/basstrombone: `hs.stabs`; bari/bari: `hs.stabs` |
| `blues-bar` | Blues bar band | blues | (keep) | drums/kit: `d.shuffle`; bass/finger: `b.boogie`; keys/upright: `k.boogie`; guitar/overdrive: `g.answers`; tenor/tenorhonk: `h.blues` |
| `bossa-quartet` | Bossa quartet | bossa | 0.45 | drums/brush: `d.bossa`; bass/upright: `b.bossa`; guitar/nylon: `g.bossa`; keys/rhodes: `k.bossa`; flute/flute: `h.long` |
| `salsa-orchestra` | Salsa orchestra | salsa | 0.75 | drums/kit: `dl.afrocuban`; perc/perc: `p.latin`; bass/finger: `b.tumbao`; keys/grand: `k.montuno`; trumpet/leadtp: `hs.hits`; trumpet/open: `hs.hits`; trombone/trombone: `hs.hits`; trombone/trombone: `hs.hits` |
| `roots-reggae` | Roots reggae band | reggae | (keep) | drums/kit: `d.onedrop`; perc/perc: `p.bongos`; bass/finger: `b.reggae`; guitar/clean: `g.skank`; keys/organ: `k.bubble`; trumpet/open: `hs.answers`; tenor/tenor: `hs.answers`; trombone/trombone: `hs.answers` |
| `ska-band` | Ska band | ska | 0.75 | drums/kit: `d.steppers`; bass/finger: `b.rootfive`; guitar/clean: `g.skank`; keys/grand: `k.skank`; trumpet/open: `hs.riff`; tenor/tenor: `hs.riff`; trombone/trombone: `hs.riff` |
| `afrobeat-orchestra` | Afrobeat orchestra | afrobeat | (keep) | drums/kit: `dl.afrobeat`; perc/perc: `p.afrobell`; bass/finger: `b.afrobeat`; guitar/clean: `g.highlife`; guitar/muted: `g.muteline`; keys/organ: `k.soul`; trumpet/open: `hs.riff`; alto/alto: `hs.riff`; tenor/tenor: `hs.riff`; bari/bari: `hs.riff` |
| `highlife-band` | Highlife band | highlife | (keep) | drums/kit: `dl.highlife`; perc/perc: `p.shaker`; bass/finger: `b.afrobeat`; guitar/clean: `g.highlife`; guitar/clean: `g.bank`; trumpet/open: `hs.riffharm`; alto/alto: `hs.riffharm`; tenor/tenor: `hs.riffharm` |
| `horns-only` | Horn section only | (keep current) | (keep) | trumpet/open; alto/alto; tenor/tenor; trombone/trombone; bari/bari |
| `rhythm-only` | Rhythm section only | (keep current) | (keep) | drums; bass; guitar; keys |

## Appendix E. MIDI controller mapping presets

| id | Name | Dynamics CCs | Vibrato | Bends | Bend range RPN | Program change | Sustain | Keyswitches |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `gm` | General MIDI | CC11 | CC1 | yes, ±2 | yes | yes | CC64 | no |
| `mod` | Sample library | CC1 + CC11 | CC21 | yes, ±2 | no | no | CC64 | no |
| `breath` | Breath controlled | CC2 + CC11 | CC1 | yes, ±2 | no | no | CC64 | no |
| `anysynth` | Any synth | CC7 | pitch bend (22 cents) | yes, ±2 | yes | no | CC64 | no |
| `keyswitch` | Keyswitch library | CC1 + CC11 | CC21 | yes, ±2 | no | no | CC64 | yes |
| `notes` | Notes only | none | off | no | no | no | no | no |

Default keyswitch notes (MIDI note number, editable per track):

| Articulation | Label | Note |
| --- | --- | --- |
| `sustain` | Sustain | 24 |
| `staccato` | Staccato | 26 |
| `marcato` | Marcato | 28 |
| `legato` | Legato | 29 |
| `mute` | Muted | 31 |
| `ghost` | Dead note | 33 |
| `slide` | Slide | 35 |
| `fall` | Fall | 36 |
| `slap` | Slap | 38 |
| `pop` | Pop | 40 |
| `doit` | Doit | 41 |
| `shake` | Shake | 43 |
| `gliss` | Glissando | 45 |
| `growl` | Growl | 47 |
| `subtone` | Subtone | 48 |
| `bend` | Bend up | 50 |

## Appendix F. Phrase bank contents

| Rhythm family | Used by feel families | Rhythm cells (after derivation) |
| --- | --- | --- |
| `funk` | funk, afrobeat, neosoul | 65 |
| `eight` | pop, rock, soul, reggae | 56 |
| `swing` | jazz, blues | 52 |
| `slow` | ballad | 53 |
| `latin` | bossa | 57 |

Line shapes (24):

| id | Name | Contour | Notes between anchors | At home in |
| --- | --- | --- | --- | --- |
| `climb` | Climb | rise | step | any |
| `descent` | Descent | fall | step | any |
| `arch` | Arch | arch | step | any |
| `valley` | Valley | dip | step | any |
| `arpup` | Arpeggio up | rise | chord | jazz, bossa, ballad, pop |
| `arpdown` | Arpeggio down | fall | chord | jazz, bossa, ballad, pop |
| `arparch` | Arpeggio arch | arch | chord | jazz, bossa, soul |
| `turn` | Turn | flat | neighbor | soul, ballad, bossa, jazz |
| `repeat` | Repeated note | flat | repeat | funk, afrobeat, reggae, rock |
| `enclose` | Enclosure | flat | enclose | jazz, bossa, blues |
| `pentup` | Pentatonic climb | rise | pent | funk, rock, afrobeat, pop, reggae, soul |
| `pentdown` | Pentatonic fall | fall | pent | funk, rock, afrobeat, pop, reggae, soul |
| `pentarch` | Pentatonic arch | arch | pent | funk, rock, afrobeat, pop, neosoul |
| `pentzig` | Pentatonic zigzag | zig | pent | funk, afrobeat, rock |
| `bluesfall` | Blues fall | fall | blues | blues, funk, soul, rock, neosoul |
| `bluescry` | Blues cry | arch | blues | blues, funk, soul, rock |
| `bluesclimb` | Blues climb | rise | blues | blues, funk, soul, rock |
| `chromup` | Chromatic run up | rise | chrom | jazz, blues, bossa |
| `chromdown` | Chromatic run down | fall | chrom | jazz, blues, bossa |
| `zigzag` | Zigzag | zig | step | any |
| `thirds` | Broken thirds | zig | chord | jazz, bossa, pop, ballad |
| `octaves` | Octave leaps | flat | octave | funk, afrobeat, rock, reggae |
| `sigh` | Leap and settle | sigh | step | soul, ballad, neosoul, pop |
| `sighpent` | Cry and fall | sigh | pent | soul, blues, rock, neosoul, reggae |

Bass schemes (8): 0 Roots, 1 Root and fifth, 2 Octaves, 3 Chord tones, 4 Walk-up, 5 Pedal, 6 Approach, 7 Top-down.

Comping touches (4): 0 Stabs, 1 Rings, 2 Scratch, 3 Mixed.

Total distinct phrases: 11,320. Per feel family:

| Feel family | Rhythms | Line phrases | Bass phrases | Comping phrases | Total |
| --- | --- | --- | --- | --- | --- |
| `funk` | 65 | 1560 | 520 | 260 | 2600 |
| `soul` | 56 | 1344 | 448 | 224 | 2240 |
| `pop` | 56 | 1344 | 448 | 224 | 2240 |
| `rock` | 56 | 1344 | 448 | 224 | 2240 |
| `jazz` | 52 | 1248 | 416 | 208 | 2080 |
| `blues` | 52 | 1248 | 416 | 208 | 2080 |
| `bossa` | 57 | 1368 | 456 | 228 | 2280 |
| `reggae` | 56 | 1344 | 448 | 224 | 2240 |
| `ballad` | 53 | 1272 | 424 | 212 | 2120 |
| `neosoul` | 65 | 1560 | 520 | 260 | 2600 |
| `afrobeat` | 65 | 1560 | 520 | 260 | 2600 |

Base rhythm cells per family, as written (x attack, X accented attack, - hold, . rest; 16 sixteenth steps):

**funk** (16 base cells)

```
fu01   x.xx|.x..|x.x-|....
fu02   ..x.|xx.x|--..|....
fu03   x..x|..x.|X--.|....
fu04   ....|x.xx|.x.X|--..
fu05   xx.x|..x.|..X-|--..
fu06   ..xx|.x.x|..X-|....
fu07   x.x.|.xx.|x..X|-...
fu08   ....|..x.|xx.x|X-..
fu09   X...|..x.|.X..|....
fu10   ..X.|....|x.X.|....
fu11   X..X|..X.|....|....
fu12   .X.x|....|..X.|....
fu13   x.xx|x.x.|.x.x|X---
fu14   X--x|.x.x|..x.|x.X-
fu15   .x.x|.x.x|X--.|..x.
fu16   x..x|.xx.|.x.x|..X-
```

**eight** (16 base cells)

```
ei01   x-x-|x---|..x-|x---
ei02   ..x-|x-x-|X---|--..
ei03   x---|x-x-|x-..|....
ei04   ....|x-x-|x-x-|X---
ei05   x-x-|x-x-|X---|....
ei06   x---|--x-|x---|--..
ei07   ..x-|x---|--x-|x-..
ei08   x-..|x-x-|--x-|X---
ei09   X...|....|..X.|....
ei10   ....|X...|....|X.x.
ei11   ..X.|..X.|....|....
ei12   X...|..x.|X...|....
ei13   x-x-|..x-|x-x-|..X-
ei14   X---|..x-|x-x-|x---
ei15   ..x-|..x-|x-x-|X---
ei16   x---|x---|x-x-|x-x-
```

**swing** (16 base cells)

```
sw01   x-x-|x-x-|x-x-|x---
sw02   ..x-|x-x-|x-..|x-x-
sw03   x---|..x-|x-x-|X---
sw04   ....|x-x-|x-x-|x-x-
sw05   x-x-|x---|....|..x-
sw06   x-x-|x-x-|x-x-|x-x-
sw07   ..x-|x-x-|X---|....
sw08   x---|x-x-|..x-|x-x-
sw09   X...|....|..x.|....
sw10   ....|..X.|....|..X.
sw11   ..X.|....|....|X...
sw12   X...|..X.|....|....
sw13   ..x-|x-..|x-x-|X---
sw14   x-..|..x-|x-x-|x-..
sw15   X---|--x-|x-x-|X---
sw16   ..x-|x-x-|..x-|x-x-
```

**slow** (17 base cells)

```
sl01   x---|----|x---|x---
sl02   x---|--x-|x---|----
sl03   ....|x---|x---|--x-
sl04   x---|----|----|x-x-
sl05   ..x-|x---|----|x---
sl06   x---|x---|x---|----
sl07   X---|----|----|----
sl08   x---|----|x---|----
sl10   x---|----|--x-|x---
sl11   x-x-|x---|----|----
sl12   ....|x---|----|x---
sl13   x---|----|x-x-|x---
sl14   ..x-|----|x---|----
sl15   x---|x-x-|----|x---
sl16   x-x-|----|x---|--x-
sl17   ....|x---|x-x-|x---
sl18   x---|----|--x-|----
```

**latin** (14 base cells)

```
la01   x--x|--x-|..x-|x---
la02   x-.x|-.x-|x-.x|-.x-
la03   ..x-|x-.x|-.x-|x---
la04   X--x|--X-|....|....
la05   ....|x-x-|.x-x|-.X-
la06   x-x-|.x-x|-.x-|x-..
la07   ..x-|..x-|x--x|--X-
la08   x--x|--x-|x-x-|X---
la09   X..X|..X.|....|....
la10   ....|X...|X...|....
la11   ..X.|..X.|..X.|....
la12   X...|..X.|....|X...
la13   x-x-|x--x|--x-|x-..
la14   .x-x|-.x-|x-x-|X---
```

## Appendix G. Recorded drummer data

2,640 groove bars (in four-bar chunks) and 646 fills.

## Appendix H. Ranges and drum map

Horn ranges (MIDI notes; `lo`/`hi` absolute, `cLo`/`cHi` comfortable, `lead` default centre of a lead line). A type's range shift is added to all five.

| Instrument | lo | hi | cLo | cHi | lead |
| --- | --- | --- | --- | --- | --- |
| trumpet | 55 | 84 | 58 | 79 | 72 |
| alto | 49 | 80 | 53 | 76 | 67 |
| tenor | 44 | 75 | 46 | 70 | 62 |
| trombone | 40 | 72 | 43 | 67 | 58 |
| bari | 36 | 65 | 37 | 60 | 50 |
| flute | 60 | 96 | 62 | 91 | 79 |

General MIDI drum notes used by the step patterns:

| Voice key | Note | Voice key | Note | Voice key | Note |
| --- | --- | --- | --- | --- | --- |
| `k` | 36 | `s` | 38 | `r` | 37 |
| `clap` | 39 | `h` | 42 | `p` | 44 |
| `o` | 46 | `R` | 51 | `bell` | 53 |
| `c` | 49 | `t1` | 50 | `t2` | 47 |
| `t3` | 43 | `tamb` | 54 | `cow` | 56 |
| `shk` | 70 | `cab` | 69 | `cm` | 62 |
| `co` | 63 | `cl` | 64 | `clave` | 75 |
| `agh` | 67 | `agl` | 68 | `bh` | 60 |
| `bl` | 61 |  |  |  |  |

## Appendix I. Starter progressions

| Name | Chart | Genre | Tempo |
| --- | --- | --- | --- |
| Neo-soul turnaround | `Dm9 | G13 | Cmaj9 | A7#9` | neosoul | 84 |
| Funk vamp | `E9 | E9 | A13 | A13 B13` | funk | 102 |
| Soul changes | `Bb | Gm7 | Eb | F7` | soul | 108 |
| Pop four-chord | `C | G | Am | F` | pop | 116 |
| Jazz ii-V-I | `Dm7 G7 | Cmaj7 A7b9 | Dm7 G7 | Cmaj7` | jazz | 144 |
| Rhythm changes A | `Bbmaj7 G7 | Cm7 F7 | Dm7 G7 | Cm7 F7 | Fm7 Bb7 | Ebmaj7 Ebm6 | Dm7 G7 | Cm7 F7` | jazz | 168 |
| 12-bar blues | `A7 | D7 | A7 | A7 | D7 | D7 | A7 | A7 | E7 | D7 | A7 | E7` | blues | 112 |
| Bossa in F | `Fmaj7 | G7#11 | Gm7 | C7b9 | Am7 D7b9 | Gm7 C7 | Fmaj7 | Gm7 C7` | bossa | 132 |
| Reggae two-chord | `Am | Am | G | G` | reggae | 76 |
| Ballad descent | `Cmaj7 | G/B | Am7 | C/G | Fmaj7 | Em7 | Dm7 | Gsus4 G` | ballad | 68 |
| Afrobeat groove | `Am7 | Am7 | D9 | D9` | afrobeat | 112 |
| Rock anthem | `D5 | A5 | Bm | G` | rock | 128 |
| Minor soul | `Cm7 | Fm7 | Abmaj7 | G7#9` | soul | 96 |

