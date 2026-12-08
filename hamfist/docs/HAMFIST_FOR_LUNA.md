# Hamfist: complete build spec for a Luna version

This document describes everything Hamfist does and how, in enough detail to rebuild it from scratch on another platform. It covers the algorithms (with the real constants), the data, the sound design, the MIDI behaviour, the UI, the tests that define "working", and a set of new features for the next version.

Read it with the data pack next to it:

| File | What it holds |
| --- | --- |
| `docs/luna-data/genres.json` | All 597 genres, fully resolved (every field filled in), plus the 24 browser groups in display order |
| `docs/luna-data/families.json` | The 86 parent styles the genres inherit from |
| `docs/luna-data/patterns.json` | Meters, drum/bass/comp pattern strings, drum voice ranks, General MIDI drum keys |
| `docs/luna-data/instruments.json` | 63 synth presets and 7 drum kits |
| `docs/luna-data/theory.json` | Every scale used, as semitone lists, and every chord token used, already parsed into intervals |

With `theory.json` a port does not need any music theory library. With `genres.json` it does not need to rebuild the family inheritance.

The reference implementation lives in `hamfist/src/`. File paths in this document are relative to `hamfist/`.

---

## Contents

1. What Hamfist is
2. Vocabulary
3. Architecture
4. Clock and transport
5. Harmony primitives
6. The smash translator (the core idea)
7. Energy and "follow"
8. Layers: what each role plays
9. The genre database
10. Computer keyboard mapping
11. MIDI in and out
12. Built-in sound engine
13. Capture and MIDI file export
14. App state, defaults and persistence
15. User interface
16. Desktop shell and packaging
17. Acceptance tests
18. New features for the Luna version
19. Porting to Luna
20. Appendix A: genre list
21. Appendix B: instruments and kits

---

## 1. What Hamfist is

Hamfist turns key smashing into music. You hit any keys on a computer keyboard or a MIDI controller, as wildly as you like, and:

- every note you hit is moved to a pitch that fits the current chord and scale of the chosen genre,
- note starts are pulled toward the beat grid,
- a band of "layers" (drums, bass, chords, arpeggio, harmony, echo, drone, counter-melody) plays along in that genre's style and gets louder and busier the harder you play,
- everything is polyphonic: fistfuls of keys become chords, never semitone clusters,
- everything that sounds is sent out as MIDI (to a DAW through a virtual port) and is kept in a 10 minute buffer you can save as a multi-track MIDI file after the fact.

The genre picks the tempo, meter, swing, scale, chord progressions, groove patterns and instruments. There are 597 genres in 24 groups.

The core loop, in one sentence: **input key → translator snaps it into the harmony → lead note plus follower notes are emitted → the sequencer, running 120 ms ahead, keeps generating the band → every event goes to every output (synth, MIDI, recorder, visuals).**

---

## 2. Vocabulary

| Term | Meaning |
| --- | --- |
| Raw pitch | The MIDI note number a key "stands for" before correction. For MIDI controllers it is the note they send; for the computer keyboard it comes from the layout map (section 10). |
| Pool | For the current chord: a weight for each of the 12 pitch classes saying whether it is a chord tone, scale tone, avoid note or forbidden. |
| Snap | Choosing the actual pitch for a raw pitch, using the pool and what is already sounding. |
| Lead | The notes the player produces (layer id `"lead"`). |
| Layer | A follower part with a role, instrument, volume, follow, density, octave, mute, solo, MIDI channel. |
| Step | One cell of the rhythm grid. 16 per bar in 4/4 (sixteenth notes), 12 per bar in 12/8 (triplet eighths). |
| Pulse | Steps between strong beats (4 in 4/4, so beats 1, 2, 3, 4). |
| Chord span | Steps per chord = steps per bar × `hr` (bars per chord). |
| Energy | 0 to 1. Rises when you play, decays when you stop. Drives how much the band plays. |
| Follow | Per layer, 0 to 1. 0 = plays at full intensity regardless of you. 1 = only plays as much as your energy allows. |
| Density | Per layer, 0 to 1. Role-specific richness (drum complexity, number of chord voices, echo repeats ...). |
| Sink | Anything that receives note events: the synth, MIDI out, the recorder. |

---

## 3. Architecture

```
  Computer keys ─┐
  MIDI devices ──┼──► Controller ──► Engine ──► Sink[] ──► Synth (Tone.js)
  Sustain CC64 ──┘        ▲            │                 ├─► MIDI out (Web MIDI port or virtual CoreMIDI port)
                          │            │                 └─► Capture (recording + visuals)
                    App state (store)  │
                          ▲            └─► getView()/getGrid() ──► UI (beat dots, chord strip, piano roll)
                          │
                          UI controls
```

Modules and their jobs:

| Module | Path | Job |
| --- | --- | --- |
| Theory | `src/engine/theory.ts` | Scales, chord tokens, pools, nearest-pitch helpers, chord voicing |
| Patterns | `src/engine/patterns.ts` | Rhythm vocabulary: drum, bass, comp patterns; meters; drum ranks; GM drum keys |
| Genres | `src/engine/genres.ts` | Progression pools, 86 families, 597 genre rows |
| Translator | `src/engine/smash.ts` | `snap()`, `nearestAllowed()`, seeded random |
| Engine | `src/engine/engine.ts` | Transport, input handling, energy, all layer generation |
| Types | `src/engine/types.ts` | `Role`, `LayerConfig`, `Sink`, `EngineView` |
| Keymap | `src/engine/keymap.ts` | Computer keyboard to raw pitch |
| MIDI file | `src/engine/smf.ts` | Standard MIDI File writer |
| Presets | `src/audio/presets.ts` | 63 synth presets, 7 kits |
| Synth sink | `src/audio/toneSink.ts` | Builds the synth graph and plays events |
| MIDI sink | `src/audio/midi.ts` | MIDI input, MIDI output, virtual port bridge |
| Capture sink | `src/app/capture.ts` | Recording buffer and visualiser data |
| Store | `src/app/store.ts` | App state, defaults, layer factory, persistence |
| Controller | `src/app/controller.ts` | Wiring: state → engine/sinks, key events, MIDI input, 20 ms tick, save |
| UI | `src/ui/*.tsx` | Top bar, genre browser, stage, piano roll, keyboard, layer rack |
| Shell | `electron/main.cjs`, `electron/preload.cjs` | Window, virtual MIDI port, file save |

**Design rule that makes everything else easy:** the engine never touches audio or MIDI directly. It only calls the `Sink` interface. To add a new output (an audio plugin host, a network stream, a DAW API), write a new sink.

```ts
interface Sink {
  noteOn(layer: string, pitch: number, vel: number /*0-1*/, time: number /*engine clock seconds*/): void;
  noteOff(layer: string, pitch: number, time: number): void;
  drum(layer: string, voice: DrumVoice, vel: number, time: number): void;
  raw?(pitch: number, time: number): void; // untranslated key, visuals only
  panic(): void;                            // silence everything now
}
```

---

## 4. Clock and transport

- **Engine clock**: seconds, `performance.now() / 1000`. All event times are on this clock. Each sink converts to its own time base.
- **Tick**: the controller calls `engine.tick(now)` every **20 ms**.
- **Lookahead**: on each tick the engine schedules every step whose time is before `now + 0.12 s` (`LOOKAHEAD = 0.12`). Events are therefore emitted up to 120 ms early with exact future timestamps.
- **Step duration**: `stepDur = (60 / bpm) * meter.stepBeats`.
- **Step time with swing**: `stepTime(n) = t0 + n * stepDur + (odd n on a sixteenth grid ? genre.swing * stepDur : 0)`. Swing only applies when `stepBeats === 0.25`. Swing values range 0 to 0.3 in the data.
- **Start**: the band starts on the first key press (`inputOn` calls `start(now)` if not playing). `t0 = now`, `nextStep = 0`, layer state cleared, random generator reseeded (seed 7).
- **Tempo change while playing**: keep the musical position. `pos = (now - t0) / stepDur_old`; set bpm; `t0 = now - pos * stepDur_new`. Engine clamps bpm to 40 to 260 (the UI clamps to 40 to 240).
- **Genre change while playing**: restart the bar so the new groove lands on a downbeat: `t0 = now + 0.03`, `nextStep = 0`. Layer state and pending echoes are cleared. Tempo is kept if the user locked it.
- **Auto-stop** ("Band waits for you"): when `autoStop` is on and no key has been down for more than **4 bars**, the engine stops generating (it does not cut ringing notes). The next key restarts it from bar 1.
- **Stop (Esc)**: `playing = false`, clear echoes, clear held keys, sustain off, energy 0, `panic()` on every sink.
- **Synth time conversion**: audio-context time = engine time + offset, where offset is the running maximum of `ctx.currentTime - performance.now()/1000` (decayed by 0.00002 per call so it can track drift). Never schedule earlier than `ctx.currentTime`. The audio context `lookAhead` is set to 0.2 s.
- **MIDI time conversion**: Web MIDI `send(bytes, timestampMs)` uses the same `performance.now()` base, so `ms = time * 1000`. For the virtual port the main process gets an absolute epoch time (`performance.timeOrigin + ms`) and waits with `setTimeout` until then.

`EngineView` (polled by the UI at animation-frame rate):

```ts
{ playing, bar, step, steps, pulse, chordIndex, chords: string[] /*symbols*/, energy, held /*keys down*/ }
```

`getGrid()` returns `{ playing, t0, bar /*seconds per bar*/, span /*bars per chord*/ }` for drawing bar lines.

---

## 5. Harmony primitives

All harmony is done on pitch classes (0 = C ... 11 = B) and MIDI note numbers. `mod12(n) = ((n % 12) + 12) % 12`.

### 5.1 Scales

A genre names a scale using tonal's scale names (`"dorian"`, `"minor pentatonic"`, `"kafi raga"`, `"pelog"` ...). `theory.json → scales` maps every name used to its semitone list, e.g. `"dorian": [0,2,3,5,7,9,10]`. Unknown names fall back to major `[0,2,4,5,7,9,11]`.

### 5.2 Chord tokens

Progressions are strings of space-separated tokens: `[b|#]<degree 1-7><chord type>`.

- Degree is measured against the **major** scale of the key regardless of the genre's scale: degree semitones `[0,2,4,5,7,9,11]`, then `b` = -1, `#` = +1. So `b7` is the flat seventh, `6m7` is the relative minor seventh.
- Chord type is any tonal chord alias: `""` (major), `m`, `7`, `maj7`, `m7`, `m9`, `maj9`, `sus4`, `sus2`, `add9`, `5` (power chord), `m7b5`, `dim`, `dim7`, `7#9`, `57b9`, `13`, `6`, `m6`, `mMaj7` ...
- Parsing result: `{ degreeOffset, intervals: number[] /*semitones from root, may exceed 12*/, type }`. All 75 tokens used are pre-parsed in `theory.json → chordTokens`.
- `chordFromToken(token, keyRoot)` → `Chord { root: mod12(keyRoot + degreeOffset), intervals, pcs: unique mod12(root + i), symbol: NOTE_NAMES[root] + type, type }`.
- Note names: `["C","Db","D","Eb","E","F","F#","G","Ab","A","Bb","B"]`.

Example: key D (2), token `b7maj7` → root `mod12(2 + 10) = 0` → `Cmaj7`.

### 5.3 The pool (which pitches are allowed right now)

`buildPool(keyRoot, scale, chord)` → `weight[12]` with values:

| Weight | Meaning |
| --- | --- |
| 0 | Chord tone (always allowed, preferred) |
| 1 | Scale tone (allowed) |
| 2 | Avoid note (allowed only as a short passing tone, heavily penalised) |
| -1 | Forbidden |

Algorithm:

1. Fill all 12 with -1.
2. Every scale pitch class (`keyRoot + s`) gets 1.
3. For every chord tone that is **not** in the scale (a borrowed chord), the pitch classes a semitone below and above it become -1 unless they are themselves chord tones. This stops the scale from clashing with a borrowed chord.
4. Every scale tone that sits a semitone **above** a chord tone (and is not itself a chord tone) becomes 2 (avoid note, the classic "4th over a major 3rd" problem).
5. Every chord tone becomes 0.

Pools are rebuilt whenever key, genre or progression changes, one pool per chord in the progression.

### 5.4 Nearest pitch with a pitch class

`nearestWithPc(target, pcs[])`: for each pitch class, try the instance at or below the target and the one an octave above; return the closest. Ties go down.

### 5.5 Chord voicing with voice leading

`voiceChord(chord, center, voices, prev?)`:

1. Copy the intervals. While there are more intervals than voices (and more than 2): drop the fifth first (if there are more than 3 notes), otherwise drop the root when more than 3 remain, otherwise drop the top note.
2. Pitch classes from what remains.
3. If there is a previous voicing: for each pitch class choose, among positions nearest to each previous note, the one with the smallest `|move| + 20 if already used + 0.08 × |distance from center|`. Otherwise place each pitch class nearest to `center`.
4. Sort, dedupe. Pad to the voice count by adding octave doublings of existing notes (up to 8 tries).
5. Fold every note into `center ± 14` semitones. Sort and dedupe again.

This is what makes the chord layer glide between chords instead of jumping.

---

## 6. The smash translator

This is the heart of Hamfist. Two functions in `src/engine/smash.ts` and the input handler in the engine.

### 6.1 `inputOn(id, raw, vel | null, now)` step by step

`id` identifies the physical key (`"KeyF"`, or `"midi:<port>:<channel>:<note>"`). `vel` is 0 to 1 for MIDI, `null` for the computer keyboard.

1. If the same id is already held, release it immediately (retrigger).
2. If the band is not playing, start it.
3. `lastInput = now`.
4. **Timing tighten.** Let `pos = (now - t0) / stepDur`. If `tighten > 0` and `pos > 0.05`:
   - `next = ceil(pos)`, `tPrev = stepTime(next - 1)`, `tNext = stepTime(next)`, `frac = (now - tPrev) / (tNext - tPrev)`.
   - If `frac > 0.3` (more than 30% past the previous grid point) and `tNext > now`: `t = now + min(0.12, tNext - now) * tighten`.
   - Otherwise `t = now` (just behind a grid point reads as "late but on it", so it is left alone).
   - Notes are only ever delayed, never moved earlier, and never by more than 120 ms × tighten.
5. `step = max(0, round((t - t0) / stepDur))`; `pool = pools[chordIndexAt(step)]` where `chordIndexAt(s) = floor(s / chordSpan) % chords.length`.
6. **Smash detection.** Keep the onset times of the last 70 ms. `smash = recentOnsets + keysHeld >= 3`.
7. **Strong beat.** `strong = step % pulse === 0`.
8. **Velocity** (computer keyboard has none): `v = 0.58 + energy × 0.24 + (strong ? 0.07 : 0) + (random - 0.5) × 0.1`, minus 0.06 when smashing. Clamp all velocities to 0.08 to 1.
9. **Snap** `raw + leadOctave × 12` with the pool, the pitches of every held key, the hand shape (`raw` and resolved pitch of each held key), `strong`, `smash`, range **36 to 98** (C2 to D7).
10. Store the held note `{ raw, pitch, on: t, vel, harm: Map<layerId, pitches[]>, released: false }`.
11. Emit `raw(raw, now)` to sinks (visuals only), then `noteOn("lead", pitch, v, t)`.
12. Spawn followers (harmony and echo layers, section 8).
13. Energy: `energy = min(1, energy + 0.13 × (0.5 + v × 0.5))`.
14. Remember melodic direction: `leadDir = sign(pitch - lastLeadPitch)`, `lastLeadPitch = pitch`. The counter-melody uses this to move in contrary motion.
15. Return the pitch (the UI shows its name on the key cap).

### 6.2 `snap(raw, ctx)`: the cost function

```
r = raw folded by octaves into [lo, hi]
for span in 7, 13, 19 (stop as soon as something is found):
  for every candidate c in [max(lo, r - span), min(hi, r + span)]:
    w = pool.weight[c mod 12]
    if w < 0: skip
    cost = |c - r|
    if w == 1: cost += (strong or smash) ? 2.2 : 0.7      // scale tone
    if w == 2: cost += (strong or smash) ? 6   : 3        // avoid note
    for each sounding pitch s:
      d = |c - s|
      d == 0 → candidate is blocked (no unisons)
      d == 1 → cost += 14                                  // never a semitone cluster
      d == 2 → cost += smash ? 2.6 : 1                     // whole-tone rub, worse in a fistful
      d == 6 → cost += 0.8                                 // tritone
    for each held key h:                                   // keep the hand shape
      if h.raw < raw and h.pitch >= c: cost += 4           // a higher key must stay above a lower key
      if h.raw > raw and h.pitch <= c: cost += 4
    if c > r: cost += 0.01                                 // deterministic tie-break, downward
    keep the lowest cost
if nothing found: take the closest allowed pitch in [lo, hi] that is not sounding
if still nothing: return r
```

Results of these weights in practice:

- A single key on a strong beat almost always lands on a chord tone. Between beats it may land on a nearby scale tone, which gives melodies passing notes.
- A fist of 8 keys becomes a spread, cluster-free chord built mostly from chord tones, in the same shape as the hand.
- Running a finger up the keyboard always goes up.

### 6.3 `nearestAllowed(target, pool, taken, chordOnly = false)`

Used by every generated part that needs "a good note near X".

```
t = round(target)
for c in t-6 .. t+6:
  w = weight[c mod 12]
  skip if w < 0 or w == 2 or (chordOnly and w != 0)
  cost = |c - t| + w × 0.6 + 50 if c in taken + 6 if c is a semitone from anything taken
return lowest cost; if none: chordOnly ? retry with chordOnly=false : t
```

### 6.4 Release, sustain and chord changes

- `inputOff(id)`: if the sustain pedal is down, mark the note released and keep it sounding. Otherwise release: note off at `max(now, on + 0.09)` (minimum 90 ms note so very short taps still speak), plus note off for every harmony note this key spawned.
- `setSustain(on)`: from CC64 (value ≥ 64 = down). When lifted, release every note marked released.
- **Chord change under a held note**: at the first step of every chord (except the very first), every held lead note whose pitch class is not a chord or scale tone in the new pool slides to `nearestAllowed(pitch, newPool, otherHeldPitches)`: note off, note on at 85% velocity.

---

## 7. Energy and "follow"

- **Decay**: every tick `energy *= exp(-dt / 2.4)` (time constant 2.4 s; dt capped at 0.5 s).
- **Floor while held**: if any key is down, `energy = max(energy, 0.28)` and `lastInput = now`.
- **Rise**: +0.13 × (0.5 + 0.5 × velocity) per note, capped at 1.
- **Layer intensity**: `I = 1 - follow + follow × min(1, energy × 1.3)`.
  - Follow 0: I is always 1.
  - Follow 1: I equals boosted energy.
- If `I < 0.04` the layer is silent this step.
- **Layer gain** for velocity scaling: `gain = 0.55 + 0.45 × I`.
- Mute removes a layer. If any layer is soloed, only soloed layers play (the lead always plays).

---

## 8. Layers: what each role plays

Every step, for each layer (skipping muted or not-soloed ones and those below the silence threshold), generate by role. Common values: `n` = absolute step, `s = n % steps` (step in bar), `bar`, `chord` and `pool` for the step, `next` = next chord, `chordStart = n % chordSpan == 0`, `toChange = chordSpan - (n % chordSpan)` (steps left in this chord). Durations never cross a chord change.

Per-layer state: `{ voicing?, arpIdx, droneUntil, counterPitch: 72, counterBusyUntil }`. `arpIdx` resets at each chord start.

`note(layer, pitch, vel, t, dur)` = noteOn at t, noteOff at `t + max(0.03, dur)`. Pitches outside 0 to 127 are dropped. Velocities are clamped to 0.02 to 1 (drums 0.05 to 1).

### 8.1 Drums (`density` label: Complexity)

Pattern from `patterns.drums[genre.drums]`: one string per voice, one character per step, patterns tile (a 32-step crash pattern hits once every 2 bars).

- Characters: `X` accent (vel 1.0), `x` hit (0.8), `o` ghost (0.34), `.` rest.
- Each voice has a rank (how essential it is): kick 0, hat 0.12, ride-bell `rd` 0.15, snare 0.2, rim 0.2, clap 0.3, percussion 0.4, cowbell 0.45, open hat 0.5, tom 0.6, crash 0.7.
- A voice plays only if `rank <= density × 1.1 + 0.1` **and** `rank <= I × 1.6 + 0.05`. So quiet playing gives kick and hats, hard playing brings in open hats, toms and crashes.
- Velocity = `base × gain + random(±0.04)`.
- **Fill**: when density > 0.5 and I > 0.55, on the last pulse of every 4th bar (`bar % 4 == 3`, `s >= steps - pulse`): each step of that pulse adds a snare (first half) or tom (second half) at velocity `0.45 + (k / pulse) × 0.4` (k = step within the pulse), so it crescendos into the next bar.
- Voices: `k` kick, `s` snare, `h` closed hat, `oh` open hat, `c` clap, `r` rim, `t` tom, `p` percussion/shaker/conga, `cb` cowbell, `rd` ride, `cr` crash.

### 8.2 Bass (Movement)

Pattern from `patterns.bass[genre.bass]`. Tokens: `1` root, `3` third, `5` fifth, `6` sixth, `7` seventh, `8` octave, `a` approach note into the next chord, `n` next chord's root (anticipation), `-` hold the previous note, `.` rest.

- Root pitch: `28 + mod12(chord.root - 4) + octave × 12`, so the root always lands in E1 (28) to D#2 (39). This keeps bass in one register however the key changes.
- **Low density** (`< 0.3`) or no pattern: root on beat 1 of each bar, plus the middle of the bar if density ≥ 0.15. Duration `min(toChange, steps/2) × stepDur × 0.92`, velocity 0.78 × gain.
- Otherwise read the token at `n % length`:
  - Count following `-` characters (stop before the chord change) as `holds`. Duration `(1 + holds) × stepDur × 0.92`.
  - `n`: next chord's root in the same register.
  - `a`: target = next root; walk down from target - 1 to target - 4 until a pitch class allowed in the current pool is found; fall back to the current root.
  - `1`, `8`: root + 0 or 12, used as is.
  - `3`, `5`, `6`, `7`: root + interval taken from the chord if present (`3` looks for 3 or 4 semitones, falling back to 5 for sus chords else 4; `5` looks for 7, 6, 8, fallback 7; `6` looks for 9, fallback 8 on minor chords else 9; `7` looks for 10 or 11, fallback 10), then passed through `nearestAllowed` so it is always in harmony.
  - Velocity 0.82 × gain on a pulse, 0.68 × gain otherwise.

### 8.3 Chords (Voices)

Pattern from `patterns.comp[genre.comp]`. Tokens: `X` accent (0.82), `x` stab (0.66), `o` soft (0.4), `-` hold, `.` rest.

- When `I < 0.3`, only play on beat 1 of the bar.
- Duration: if followed by holds, `(1 + holds) × stepDur × 0.97`; otherwise count the rests after it (up to 4, not past the chord change) and use `min(gap, 2) × stepDur × 0.82`.
- Voices: `3 + round(density × 2)` (3 to 5).
- Voicing: `voiceChord(chord, 59 + octave × 12, voices, previousVoicing)` (centre B3), stored for next time.
- Each voice is offset by 5 ms (`t + i × 0.005`) for a slight strum.

### 8.4 Arpeggio (Range)

- `rate` = `genre.arp[1]` (steps per note: 1 = every step, 2 = every other step, 4 = every beat). If density > 0.7 and rate > 1, halve it.
- Notes: root nearest `55 + octave × 12 - 5`, then every chord interval mod 12 sorted, for 1 octave (density < 0.35) or 2, plus the top root.
- Shape `genre.arp[0]`, with `i` = running index (reset each chord), `len` = note count:
  - `up`: `i % len`; `down`: `len - 1 - i % len`
  - `updown`: period `2·len - 2`, `k = i % period`, `k < len ? k : period - k`
  - `converge`: alternate bottom and top moving inward
  - `random`: random index
  - `broken`: `(floor(i/2) + (i odd ? 2 : 0)) % len`
  - `alberti`: `[0, 2, 1, 2][i % 4] % len`
- Velocity 0.7 × gain on a pulse, 0.56 otherwise. Duration `min(rate × stepDur × 0.9, 0.6 s)`.

### 8.5 Harmony (Voices)

Reacts to each lead note immediately (not on the grid).

- Targets relative to the lead pitch `p`: `p + 4` (a third above); add `p - 8` (a sixth below) when density > 0.34; add `p + 9` (a sixth above) when density > 0.67.
- Each target goes through `nearestAllowed(target, pool, heldPitches + already chosen)`, then `+ octave × 12`. Drop results equal to `p` or outside 0 to 127.
- Velocity 0.72 × lead velocity, staggered by 4 ms per voice.
- The notes are stored on the held key and released with it.

### 8.6 Echo (Repeats)

Also reacts to each lead note.

- Delay: 3 steps on sixteenth grids (a dotted eighth), 2 steps on triplet grids.
- Repeats: `1 + round(density × 3)` (1 to 4). Repeat k: time `t + k × delay`, velocity `vel × 0.62^k`, duration `delay × 0.7`, pitch `p + octave × 12`.
- Echoes wait in a queue. When one comes due (within the lookahead), it is **re-snapped to the chord that is playing then** with `nearestAllowed`, so echoes follow chord changes instead of clashing.

### 8.7 Drone (Fullness)

- Once per chord (when `n >= droneUntil`): root nearest `48 + octave × 12` (C3), plus the chord's fifth (7, or 6/8 for diminished/augmented). Add the octave when density > 0.5 and the chord's second interval an octave up when density > 0.8.
- Velocity 0.55 × gain, duration the rest of the chord × 0.985. `droneUntil = n + toChange`.

### 8.8 Counter-melody (Chattiness)

A generative line that answers the player instead of talking over them.

- Only on a unit grid: every 2 steps on sixteenth grids, every step on triplet grids. Skip while the previous counter note is still sounding.
- Probability to play: `(0.2 + 0.55 × density) × (0.4 + 0.6 × I)`, × 0.45 if the player is holding keys, × 1.4 on a pulse.
- Centre: `67 + octave × 12 - leadDir × 3` (moves opposite the player's direction).
- Move: random from {-3, -2, -1, 1, 2, 3}, + a pull of ±2 toward the centre when more than 7 semitones away, - leadDir; scaled by 1.7. New pitch = `nearestAllowed(prev + move × 1.7, pool, heldPitches, chordOnly = onPulse)`.
- Length 1 to 3 units, capped at the chord change. Velocity `(0.5 + random × 0.15) × gain`.

### 8.9 Default layer settings (from the role table)

| Role | Name in UI | Blurb | Default follow | Default density | Density label | Default volume | Auto instrument |
| --- | --- | --- | --- | --- | --- | --- | --- |
| drums | Drums | The genre's groove, building as you play harder | 0.6 | 0.65 | Complexity | 0.72 | genre `kit` |
| bass | Bass | Walks the chord roots in the genre's bass style | 0.5 | 0.7 | Movement | 0.78 | genre `bassI` |
| chords | Chords | Comps the progression with smooth voice leading | 0.6 | 0.5 | Voices | 0.62 | genre `chords` |
| arp | Arpeggio | Runs up and down the current chord | 0.7 | 0.5 | Range | 0.62 | genre `arpI` |
| harmony | Harmony | Shadows every note you play in thirds and sixths | 1.0 | 0.4 | Voices | 0.62 | genre `lead` |
| echo | Echo | Repeats your phrases, re-pitched to the next chord | 1.0 | 0.4 | Repeats | 0.62 | genre `arpI` |
| drone | Drone | Holds the root and fifth under everything | 0.4 | 0.4 | Fullness | 0.62 | genre `pad` |
| counter | Counter-melody | Answers you in the gaps between phrases | 0.8 | 0.5 | Chattiness | 0.62 | genre `arpI`, or `chords` if `arpI` equals `lead` |

Other layer defaults: octave 0 (range -3 to +3), mute off, solo off, instrument `"auto"` (follow the genre). MIDI channel: drums always 10; others take the lowest free channel from 2 to 16, skipping 10 (16 if all are taken). The lead is channel 1. A new app starts with Drums, Bass and Chords.

Layers can be added without limit and multiple layers of the same role are allowed (two arps with different octaves and instruments work fine).

---

## 9. The genre database

### 9.1 Schema

Every genre (see `genres.json`) has:

| Field | Type | Meaning |
| --- | --- | --- |
| `id` | string | Slug of the name (`lo-fi-hip-hop`). Lowercase, `&` → `and`, non-alphanumerics → `-` |
| `name` | string | Display name |
| `family` | string | Parent family id |
| `group` | string | Browser group (one of 24) |
| `bpm` | number | Default tempo |
| `meter` | `"4/4" \| "12/8" \| "3/4" \| "6/8" \| "7/8" \| "5/4"` | Grid |
| `swing` | 0 to 0.3 | Late push of odd sixteenths |
| `scale` | string | Key into `theory.json → scales` |
| `progs` | string[] | Chord progressions (tokens, section 5.2). The user can cycle them ("Changes n/m") |
| `hr` | 1, 2 or 4 | Bars per chord |
| `drums`, `bass`, `comp` | string | Pattern ids in `patterns.json` |
| `arp` | `[shape, rate]` | Arpeggio shape and steps per note |
| `kit` | string | Drum kit id |
| `lead`, `chords`, `bassI`, `pad`, `arpI` | string | Instrument preset ids for each part |

### 9.2 How the data is authored

- `P`: about 60 named progression pools (`pop`, `jazz`, `neosoul`, `flamenco`, `raga` ...).
- `base` style: 110 bpm, 4/4, no swing, major, pop progressions, 1 bar per chord, pop drums/bass, quarter-note comp, arp up every 2 steps, acoustic kit, grand piano lead, electric piano chords, finger bass, warm pad, synth pluck arp.
- 86 **families** override `base` (e.g. `trap`: 140 bpm, harmonic minor, trap progressions, 2 bars per chord, trap drums, sub bass, 808 kit, bell lead).
- 597 **rows** `[name, family, bpm?, overrides?]`, grouped by `"#Group"` markers. Each genre = family + bpm + overrides.

### 9.3 Meters

| Meter | Steps/bar | Step length (quarter notes) | Pulse (steps) |
| --- | --- | --- | --- |
| 4/4 | 16 | 1/4 (sixteenths) | 4 |
| 12/8 | 12 | 1/3 (triplet eighths) | 3 |
| 3/4 | 12 | 1/4 | 4 |
| 6/8 | 12 | 1/4 | 6 |
| 7/8 | 14 | 1/4 | 4 |
| 5/4 | 20 | 1/4 | 4 |

Swing only applies to grids with 1/4 step length. 12/8 genres get their shuffle from the triplet grid itself.

### 9.4 Pattern grammar summary

- One character per step. A pattern shorter than the bar tiles; a longer one spans several bars (index with `n % length`).
- Drums: `x X o .` per voice. 69 drum patterns.
- Bass: `1 3 5 6 7 8 a n - .`. 47 bass patterns.
- Comp: `x X o - .`. 35 comp patterns.

### 9.5 Group sizes

Pop 53, Rock 51, Metal 26, Blues 12, Country 19, Folk 30, Jazz 32, Soul & Funk 28, Hip-Hop 33, House 28, Techno 17, Trance 11, Bass Music 33, Electronic 29, Ambient 12, Reggae 10, Latin 44, Caribbean 6, African 24, Middle East 13, South Asia 15, Asia Pacific 25, Classical 26, Screen 20. Total 597. Full names in Appendix A.

### 9.6 Adding a genre

Add a row under the right `#Group` marker: `["Name", "familyId", bpm, { overrides }]`. The tests (section 17) check that the scale exists, every chord token parses, every pattern id exists, patterns fit the meter, and every instrument and kit id exists.

---

## 10. Computer keyboard mapping

Four rows, laid out like an isomorphic instrument. Left to right climbs in whole steps; each row up starts a fifth higher. The exact notes do not matter (the translator re-pitches everything); only the shape does.

`raw = 45 + row × 7 + col × 2`

| Row | Keys (by `KeyboardEvent.code`) |
| --- | --- |
| 0 (bottom) | Z X C V B N M , . / |
| 1 | A S D F G H J K L ; ' |
| 2 | Q W E R T Y U I O P [ ] \ |
| 3 (top) | ` 1 2 3 4 5 6 7 8 9 0 - = |
| Space | raw 38 (a low bass note) |

Rules: use physical key codes (layout independent). Ignore keys with Cmd, Ctrl or Alt held. Ignore auto-repeat. Don't capture keys while a text field or select has focus (range sliders are fine). Releasing focus from the window releases every held key.

---

## 11. MIDI in and out

### 11.1 Input

- Listen to every MIDI input except our own virtual port (any port whose name contains "Hamfist", to avoid a feedback loop).
- Note on with velocity > 0 → `inputOn("midi:<portId>:<channel>:<note>", note, velocity / 127)`.
- Note off, or note on with velocity 0 → `inputOff(sameId)`.
- CC 64 → sustain (`value >= 64` = down).
- Hot-plugging: rebind on state change and refresh the port lists.

### 11.2 Output

- Choices: "Built-in sounds only" (no MIDI out), any system MIDI output, or the **"Hamfist (virtual port)"** that the desktop app creates. The virtual port appears to every DAW on the Mac as a MIDI source called "Hamfist", with no IAC setup.
- Each part has its own channel: lead on 1, drums on 10, other layers on 2 to 16.
- On configure (and when switching output), send a Program Change with the General MIDI number of the part's instrument (not on channel 10).
- Note on `0x90|ch, pitch, max(1, round(vel × 127))`; note off `0x80|ch, pitch, 0`.
- Drums: note on `0x99, GM key, vel`, note off 60 ms later. GM keys: kick 36, snare 38, closed hat 42, open hat 46, clap 39, rim 37, tom 45, percussion 70 (maracas), cowbell 56, ride 51, crash 49.
- Panic: on every channel, CC 123 (all notes off) and CC 64 = 0.
- Timestamps are sent ahead (up to 120 ms early) so timing on the DAW side is sample accurate as far as the MIDI stack allows.

### 11.3 Virtual port bridge (desktop shell)

- Main process creates the port with `@julusian/midi` (`new Output(); openVirtualPort("Hamfist")`).
- Renderer calls `midiSend(bytes, epochMs)` over IPC. Main sends immediately if due within 1 ms, otherwise schedules with `setTimeout`.
- On Linux without an ALSA sequencer the port cannot be created; the option is simply hidden.

---

## 12. Built-in sound engine

Everything is synthesised (no samples), so the app works offline and the build stays small. The reference uses Tone.js. Any synth engine works if it can do subtractive mono voices with a filter envelope, 2-operator FM, multi-partial oscillators, and the simple drum recipes below.

### 12.1 Mix bus

```
each part: synth → [drive] → [lowpass] → [vibrato 5.2 Hz] → [tremolo 4.6 Hz] → [chorus 0.9 Hz] → part gain
part gain → master
part gain → reverb send (preset.rev, default 0.12) → reverb (decay 2.8 s, pre-delay 12 ms, 100% wet) → master
part gain → delay send (preset.dly, default 0)    → feedback delay (dotted eighth = 0.75 × beat, feedback 0.32) → master
master gain 0.62 → compressor (threshold -18 dB, ratio 3.5, attack 10 ms, release 200 ms) → limiter (-1 dB) → output
```

- Part gain = `volume² × 1.2`, ramped over 50 ms.
- Synth volume = `preset.gain - 9` dB. Max polyphony 36 per part.
- The delay time follows the tempo (ramped over 100 ms).
- When an instrument changes, the old one is released and disposed after 2.5 s so tails ring out.

### 12.2 Preset schema (`instruments.json → presets`)

| Field | Meaning |
| --- | --- |
| `id`, `name`, `cat` | Identity and menu category (Keys, Mallets, Organ, Guitar, Strings, World, Bass, Brass, Synth) |
| `gm` | General MIDI program number (0 based) for MIDI out and export |
| `voice` | `"mono"` subtractive voice with filter envelope, `"fm"` 2-operator FM, `"synth"` plain oscillator + amp envelope. All are played polyphonically |
| `osc` | Oscillator: `{type: "sawtooth" | "square" | "triangle" | "pulse", width}`, `{type: "custom", partials: [...]}` (additive harmonics), or `{type: "fatsawtooth", count, spread /*cents*/}` (detuned stack) |
| `env` | Amp envelope `[attack, decay, sustain, release]` in seconds (sustain 0 to 1) |
| `filt` | Mono only: 24 dB lowpass, `base` Hz, sweeps up `oct` octaves by its own `env`, resonance `q` (default 1) |
| `harm`, `index`, `modEnv` | FM only: harmonicity ratio, modulation index, modulator envelope (sine carrier and modulator) |
| `gain` | dB trim |
| `lp` | Static lowpass Hz |
| `drive` | Distortion amount 0 to 1 (2× oversampled) |
| `vibrato`, `tremolo` | Depth 0 to 1 |
| `chorus` | Boolean (depth 0.5, 3.5 ms, 45% wet) |
| `rev`, `dly` | Send levels |

### 12.3 Drum kits (`instruments.json → kits`)

Each kit has kick `{freq, decay, drop /*pitch decay s*/, oct /*pitch sweep octaves*/}`, snare `{decay, tone Hz, gain dB}`, `hat` decay, `lp` (kit lowpass Hz), `gain` dB, and `latin` (swaps shaker for conga and changes rim, tom, cowbell). Kit chain: voices → volume (`gain - 4` dB) → lowpass → kit gain → master, with a 0.07 reverb send.

| Voice | Recipe |
| --- | --- |
| Kick | Sine membrane (pitch drop) at `kick.freq`, decay `kick.decay`, +2 dB |
| Snare | Membrane at `snare.tone` (decay 0.11, -8 + gain dB) + white noise through 1.8 kHz highpass (decay `snare.decay`, -9 + gain dB) |
| Closed hat | White noise through 8 kHz highpass, decay `hat`, -16 dB |
| Open hat | Same filter, decay 0.26, -18 dB |
| Clap | Pink noise through 1.3 kHz bandpass (Q 1.4), decay 0.16, -3 dB |
| Rim | Short membrane at 520 Hz (1900 latin), -10 dB |
| Tom | Membrane at 105 Hz (150 latin), decay 0.28, -5 dB |
| Percussion | Shaker: noise through 5.2 kHz highpass, decay 0.05, -19 dB. Latin kit: conga membrane at 250 Hz (loud) or 330 Hz (soft) |
| Cowbell | Square pair 545 + 815 Hz, decay 0.14, -20 dB. Latin: single 2450 Hz, decay 0.05, -14 dB |
| Ride | Metallic FM (harmonicity 5.1, index 20, resonance 5 kHz) through 6 kHz highpass, -27 dB |
| Crash | White noise through 6 kHz highpass, decay 1.1, -17 dB, velocity × 0.8 |

Two hits on the same monophonic drum at the same instant are separated by 2 ms.

---

## 13. Capture and MIDI file export

### 13.1 Always-on capture

The capture sink stores every note on, note off and drum hit for every part, for the last **10 minutes** (trimmed once a part has more than 5000 events). Nothing has to be armed: you play, and if something good happened, you press **Save MIDI**.

It also keeps short-lived visual data (last 14 s): notes with start and end, raw key hits, drum hits by lane, and "links" from each raw key to the pitch it became.

### 13.2 Standard MIDI File writer

- Format 1, PPQ 480. Ticks = `round((time - firstEventTime) × 480 × bpm / 60)`.
- Track 0: name "Hamfist", tempo meta (`60,000,000 / bpm` µs per quarter), end of track.
- One track per part that has events: name meta (`"You (Grand Piano)"`, `"Bass (Upright Bass)"`, `"Drums"` ...), program change (except channel 10), then events. Note offs sort before note ons at the same tick. Drum notes are on channel 10 with a 1/32-note length.
- File name: `Hamfist <Genre name> <YYYY-MM-DD-HH-MM>.mid`. The desktop app shows a Save dialog (default folder: Music); the web build downloads it.
- If nothing has been played: toast "Nothing to save yet. Play something first."

---

## 14. App state, defaults and persistence

```ts
{
  genreId: "lo-fi-hip-hop",   keyRoot: 0 /*C*/,   bpm: genre.bpm,   tempoLocked: false,
  progIndex: 0,   tighten: 0.6,   autoStop: true,
  lead: { instrument: "auto", volume: 0.8, octave: 0, channel: 1 },
  layers: [Drums, Bass, Chords],
  midiOut: "",
  // session only, not saved:
  audioReady, midiIns, midiOuts, midiError, toast
}
```

- Persisted to local storage under `hamfist-v1`: genre, key, bpm, tempo lock, tighten, auto-stop, lead, layers.
- Changing genre resets `progIndex` to 0 and sets bpm to the genre's unless tempo is locked.
- Every state change is synced to the engine and sinks (genre, key, tempo, progression, options, layers, instruments, MIDI channels and programs, output port). Instruments marked `"auto"` resolve through the current genre (table in 8.9), so switching genre re-voices the band automatically.
- Audio starts on the first key press or pointer press (browsers and Electron require a user gesture). Failure shows "Audio could not start. Check your output device."

---

## 15. User interface

### 15.1 Design direction

A focused instrument, not a dashboard. Calm neutrals, one accent colour that always means "this is you", big type for the things you glance at while playing (genre, chord), small mono type for numbers. Works in light and dark mode following the system.

**Tokens**

| Token | Light | Dark |
| --- | --- | --- |
| `bg` | #ededef | #0b0b0d |
| `panel` | #f8f8f9 | #131316 |
| `raise` | #ffffff | #1c1c20 |
| `sunk` | #e4e4e7 | #08080a |
| `line` | black 9% | white 8% |
| `line-strong` | black 20% | white 22% |
| `ink` | #17171b | #ececf0 |
| `ink-2` | #4c4c56 | #a5a5b0 |
| `ink-3` | #6c6c77 | #80808c |
| `accent` | #f0531f (vermilion) | #ff6a3d |
| `accent-soft` | accent 14% | accent 16% |

- Fonts: Geist (UI) and Geist Mono (numbers, chord symbols, key labels). Base size 13 px.
- Shape rule: panels 14 px radius, controls 8 px, key caps 6 px, toggles full pill.
- Easing `cubic-bezier(0.16, 1, 0.3, 1)`. Spring transitions for popovers and toasts. Respect "reduce motion" (no animated roll scrolling, no transitions).
- Icons: Phosphor icon set only. No emoji.
- Layering: stage canvas 0, panels 1, popovers 20, toast 30.
- Copy style: short, plain, no em dashes.

### 15.2 Layout

Window opens at 1320 × 840, minimum 1100 × 680. macOS hidden-inset title bar (traffic lights over the top bar, top bar is the drag region).

```
┌───────────────────────────────── Top bar ─────────────────────────────────┐
│ Hamfist │ Key │ Tempo [lock] │ Tighten timing ── │ Band │ MIDI out │ Save MIDI │ Stop │
├──────────────┬────────────────────────────────────────┬───────────────────┤
│ Genres 264px │ Stage (flexible)                        │ Layers 336px      │
│ search       │ Genre title        beat dots            │ "You" strip       │
│ group pills  │ chord strip ............ Changes 2/5    │ layer cards ...   │
│ grouped list │ ┌ piano roll canvas ─────────────────┐  │                   │
│              │ │ big current chord                  │  │ + Add layer       │
│              │ └────────────────────────────────────┘  │                   │
│              │ on-screen keyboard (4 rows + space)     │                   │
└──────────────┴────────────────────────────────────────┴───────────────────┘
```

Below 1024 px wide, a single column: top bar scrolls horizontally, stage first (at least 72% of the viewport height), then genres, then layers.

### 15.3 Top bar

- **Key**: select C to B.
- **Tempo**: number field 40 to 240, plus a lock toggle. Tooltip: "Tempo follows the genre. Click to lock." / "Tempo is locked. Click to follow the genre."
- **Tighten timing**: slider 0 to 1 (section 6.1).
- **Band**: "Waits for you" (auto-stop on) or "Keeps playing".
- **MIDI out**: "Built-in sounds only", the virtual port, or system outputs.
- **Save MIDI**: exports the capture (section 13).
- **Stop** (Esc): stops and silences everything.
- Pressing Enter or Esc in a field, or picking from a select, returns focus to the instrument so keys play again.

### 15.4 Genre browser

- Search field (placeholder "bossa, drill, waltz") matching genre name and group, case-insensitive; clear button. No results shows a reset link.
- Horizontally scrolling group pills (tablist), "All" plus 24 groups; fades out at the right edge.
- Grouped list with sticky group headers (headers only in "All" with no search). Each row: name and bpm (mono). Selected row uses the accent.
- **Arrow Up / Down step through the visible list at any time**, even mid-performance, so you can flip genres while the band plays. The new genre starts on the next downbeat.

### 15.5 Stage

- Genre title (28 px semibold) with group, bpm (mono) and meter underneath.
- Beat dots: one per pulse; the current one stretches and lights up.
- Chord strip: one chip per chord of the current progression (mono 13 px, min width 52 px, 36 px tall). The sounding chord is highlighted.
- "Changes n/m" button cycles through the genre's progressions. Tooltip: "Try another chord progression for this genre".
- Piano roll canvas (section 15.6) with the current chord symbol huge (44 px mono) in the top-left corner while playing.
- Empty state (before the first note): "Hit any keys." and "Mash this keyboard or a MIDI controller. Every note lands in key and on the beat, and the band follows your hands." Below it: which MIDI inputs are being listened to (or "No MIDI controller found. The computer keyboard works on its own.") and "Sound starts with your first key." until audio is running. It fades out on the first note.
- On-screen keyboard: 4 rows + space bar, max 720 px wide. Caps light up in the accent when pressed and show the name of the note they produced (e.g. "F#4"). Caps are clickable/touchable (pointer down = key down).

### 15.6 Piano roll

Canvas, redrawn every animation frame directly from the capture buffer (not through the UI framework).

- 9 seconds of history; "now" at 88% of the width; pitch range 26 to 100; a 46 px drum lane strip at the bottom.
- Bar lines; heavier at chord changes.
- Layer notes: thin bars (4 px) in ink at 14 to 42% opacity (earlier layers stronger).
- Lead notes: 6 px accent bars on top.
- Raw key hits: small hollow rings in ink-3 that fade over 3 s.
- Correction links: a fading accent line from each raw key to the note it became. This makes the translation visible: you can see Hamfist catching your mistakes.
- Drum hits: ticks in the drum lane (kick, tom, snare/rim, clap, percussion, cowbell, hats, ride/crash), opacity by velocity.
- Follows the theme colours live and supports high-DPI.

### 15.7 Layer rack

- Header "Layers".
- **You** strip (accent): instrument picker ("Auto (genre)" + all presets grouped by category), volume, octave -3 to +3, MIDI channel.
- **Layer card** per layer: role name (tooltip = blurb), mute, solo, remove; instrument or kit picker (with "Auto"); Volume, Follow and a role-named density slider (Complexity, Movement, Voices, Range, Voices, Repeats, Fullness, Chattiness); octave stepper; MIDI channel (drums fixed at 10).
- **Add layer**: opens "What should follow you?" listing the 8 roles with their blurbs.
- Toast at the bottom centre for 3.2 s for saves and errors.

### 15.8 Accessibility

All icon buttons have labels. Selects and sliders are native controls with labels. The roll is decorative (the chord strip and title carry the same information). Keyboard: everything reachable by Tab; Esc stops; arrows change genre.

---

## 16. Desktop shell and packaging

- Electron window: 1320 × 840 default, min 1100 × 680, hidden-inset title bar, background throttling off (timers must keep running when the window is in the background, or the band stutters).
- Permissions: MIDI (and MIDI sysex check) are granted automatically inside the app.
- IPC: `midi:virtual` (create port, returns true/false), `midi:send` (bytes + epoch ms), `file:save-midi` (shows Save dialog, writes bytes, returns the path).
- Preload exposes `window.hamfist = { platform, virtualMidi(), midiSend(bytes, ms), saveMidi(name, bytes) }`.
- Build: Vite bundles the UI (all JS dependencies are bundled). The only runtime native dependency is `@julusian/midi`, unpacked from the asar.
- electron-builder: app id `app.hamfist.desktop`, macOS dmg and zip for arm64 and x64, ad-hoc signed (`identity: "-"`), so first launch needs right-click → Open. CI: GitHub Actions on `macos-latest` runs the tests then builds, artifact `Hamfist-macOS` (`.github/workflows/hamfist-mac.yml`).

---

## 17. Acceptance tests

These define "working". Any port should pass equivalents (reference: `tests/engine.test.ts`).

1. **Genre data is valid**: more than 400 genres with unique ids and more than 15 groups; every genre's scale exists, every chord token parses, every drum/bass/comp id exists, every pattern's length is a whole multiple of the meter's steps per bar, every instrument and kit id exists.
2. **Every genre stays in harmony**: for each of the 597 genres (key = index mod 12), smash random handfuls of keys with every role active for 6 seconds (seeded). More than 10 notes must sound, and every note's pitch class must be allowed (weight ≥ 0) by at least one chord pool of the genre's first progression.
3. **Polyphony without clusters**: pressing 8 keys at once yields 8 lead notes, all distinct and no two a semitone apart, and releasing them yields 8 note offs.
4. **No stuck notes**: after release and stop, every note on has a matching note off for every part.
5. **Every role produces sound**: with all 8 roles added, each one emits events, and the chord layer sounds at least 3 notes together.
6. **Follow makes layers breathe**: with auto-stop off, play for 6 s then stop; a layer with high follow plays much less (or nothing) after 22 s than in the first 6 s.
7. **Auto-stop**: with auto-stop on, the engine stops after 4 idle bars; with it off, it keeps going.
8. **MIDI file structure**: the export has a valid header, the right number of tracks, tempo meta, program changes, drums on channel 10.

Manual checks: audio is not clipping (peak below 0 dBFS with all 8 layers in the loudest genres), the virtual port appears in a DAW, a MIDI controller's notes and sustain pedal work, genre switching mid-play lands on a downbeat.

---

## 18. New features for the Luna version

Everything above is the current app. These are the additions I recommend, in priority order. Each has enough detail to implement.

### 18.1 Sync to the host (top priority for use inside a DAW)

- **MIDI clock in**: if a clock source is selected, follow its tempo (average the 24 ppqn intervals over the last beat) and its Start/Stop/Continue/Song Position messages. On Start, `t0` = the time of the Start message; bars line up with the host's bars.
- **MIDI clock out**: send 24 ppqn clock, Start and Stop on the selected output, so the DAW can follow Hamfist instead.
- **Ableton Link** (optional): join a Link session for tempo and phase.
- When synced, the tempo field is replaced by "Synced to <source>" and auto-stop is disabled (the host decides).

### 18.2 Quantised genre switching and transitions

- Queue a genre change to the next bar (or next chord change), shown as "Next: Bossa Nova" on the stage.
- Play a transition: a fill in the outgoing genre's last pulse (the existing fill logic, forced on) plus a crash on the first downbeat of the new one.
- Option: "Switch at" Bar / Chord / Now.

### 18.3 Song sections ("Scenes")

- Up to 8 scenes, each storing: progression index, layer mute map, per-layer density offset, energy floor, optional genre.
- Trigger with F1 to F8, MIDI program change, or MIDI notes on a chosen pad channel. Switches land on the next bar.
- A strip of scene buttons under the chord strip. "Capture scene" saves the current state.

### 18.4 Left hand sets the chords ("Chord follow")

- Option with a split point (default C3 on MIDI, the Space bar plus bottom row on the computer keyboard).
- Notes below the split are not snapped; their pitch classes are matched against chord templates (major, minor, 7, maj7, m7, sus2, sus4, dim, aug, 6, m6, 9) with a score of `matches × 2 - extras - missing root penalty`. The best match replaces the progression's chord until the keys are released.
- Pools are rebuilt live from the detected chord, so everything else (right-hand snapping, bass, chords, arp) follows the player's harmony.

### 18.5 Per-layer MIDI routing and "MIDI only" layers

- Each layer can choose its own output port (not just a channel), and can be set to "MIDI only" (no built-in sound) so the DAW's instruments do the sound while Hamfist does the playing.
- A "DAW mode" preset: all parts MIDI only, virtual port, clock in.

### 18.6 Loop capture

- "Keep last 4 / 8 / 16 bars" buttons that export a bar-aligned MIDI clip (cut at bar lines, notes trimmed at the edges) instead of the whole 10 minutes. Drag the clip out of the app into the DAW.
- "Retro record": the capture already has everything, so the clip can be taken after the fact.

### 18.7 Humanise and feel

- Global "Feel" slider: per-layer random timing jitter up to ±12 ms and velocity jitter ±0.08, scaled by the slider.
- Per-layer "Push / Lay back" offset (-20 to +20 ms) so bass can sit behind the beat and hats ahead.
- Swing override slider (0 to 0.3) that replaces the genre swing when set.

### 18.8 Expressive input

- Velocity curve choice (soft, linear, hard) for MIDI controllers.
- Channel aftertouch and mod wheel feed energy (adds `value × 0.5` to the energy floor), so pressing harder makes the band bigger without playing more notes.
- Pitch bend passes through to the lead part on MIDI out.
- MPE controllers: treat each channel as a separate finger; per-note pressure goes to the lead's filter cutoff.

### 18.9 Scale and mode override

- A "Scale" select next to Key: "Genre default" or any scale from `theory.json`. Pools use it instead of the genre scale.
- "Strict" toggle: only chord tones (weight 0) allowed for the lead, for beginners or for very consonant results.

### 18.10 Saved bands and undo

- Save the whole setup (genre, key, tempo, layers, scenes) as a named "Band"; a Bands menu to recall them. Export and import as JSON.
- Undo / redo for layer and setting changes (Cmd+Z / Shift+Cmd+Z), keeping 50 steps.

### 18.11 Genre discovery

- "Surprise me" button (picks a random genre, avoiding the last 10).
- Mood tags (chill, dark, happy, epic, dance, sad, weird) computed from data: scale brightness (major/lydian = bright, phrygian/minor = dark), bpm bands, kit. Filter chips in the browser.
- Mix and match: per-layer genre override, e.g. drums from Afrobeats under harmony from Bossa Nova.

### 18.12 Practice mode ("Show me")

- Light the on-screen key caps that would produce chord tones right now (run `snap` on each key's raw pitch with an empty context and check the weight). Fades with the chord changes. Good for learning which hand shapes give which sounds.

### 18.13 Audio bounce

- Render the captured take offline through the same synth graph to a 48 kHz WAV, one stem per part or a stereo mix.

### 18.14 Touch and other inputs

- Full-screen pad mode for touchscreens: the on-screen keyboard becomes large pads; multi-touch is polyphonic.
- Gamepad support: buttons map to the bottom two rows, triggers to energy.

---

## 19. Porting to Luna

I could not find a skill or plugin named "Luna" in this account, the skill catalog or the plugin directory, so this document is written to be platform neutral. Here is how it maps onto the three things "Luna" most likely means.

### 19.1 If Luna is a JavaScript / TypeScript environment

Reuse the engine as is. `src/engine/` is plain TypeScript with no DOM access; its only dependency is `tonal`, which `theory.json` replaces (swap `scaleIntervals` and `parseToken` for lookups into the JSON). Then:

1. Copy `src/engine/*` and the data pack.
2. Write a `Sink` for Luna's audio or MIDI output (section 3).
3. Call `engine.tick(now)` every 20 ms from a timer that is not throttled in the background.
4. Feed key or MIDI events to `engine.inputOn` / `inputOff` / `setSustain`.
5. Rebuild the UI with Luna's components following section 15.

### 19.2 If Luna is Universal Audio's LUNA recording system (macOS DAW)

Two routes:

- **Today, no code changes**: run Hamfist next to LUNA. In Hamfist set MIDI out to "Hamfist (virtual port)". In LUNA create instrument tracks with their MIDI input set to the "Hamfist" source, one track per channel (lead 1, drums 10, layers 2 onward). Arm and record. Hamfist plays and LUNA records the MIDI and plays it through LUNA's own instruments. Set Hamfist's tempo to the session tempo (or add MIDI clock sync, feature 18.1).
- **As a plugin**: port the engine to C++ (JUCE) as an Audio Unit that outputs MIDI, with the built-in synth optional. Before committing to this route, check UA's documentation for which plugin types LUNA hosts and whether it routes MIDI generated by a plugin to other tracks; I have not been able to verify that. The engine ports directly: replace `performance.now()` with the host's sample position and tempo from the plugin's playhead, run `scheduleStep` for every step that falls inside the current audio block (instead of a 120 ms lookahead), and emit MIDI events with sample offsets.

### 19.3 If Luna is another language or framework (Swift, Kotlin, Python, C#, Rust ...)

Port in this order; each step is testable on its own:

1. Data: load the five JSON files.
2. Theory: `mod12`, `chordFromToken` (lookup), `buildPool`, `nearestWithPc`, `voiceChord` (section 5).
3. Translator: `snap`, `nearestAllowed`, a seeded PRNG (mulberry32 below, so results match the reference) (section 6).
4. Engine: transport, input, energy, the eight roles (sections 4, 7, 8). Run tests 2 to 7 from section 17 with a fake sink that records events.
5. MIDI file writer (section 13), then test 8.
6. MIDI in/out for the platform (section 11).
7. Synth (section 12) or skip it and only send MIDI.
8. UI (section 15).

mulberry32, for identical random sequences across languages (all arithmetic 32-bit unsigned):

```
state = seed
next():
  state = state + 0x6D2B79F5
  t = state
  t = imul(t ^ (t >>> 15), t | 1)
  t ^= t + imul(t ^ (t >>> 7), t | 61)
  return ((t ^ (t >>> 14)) >>> 0) / 4294967296
```

The engine seeds it with 7 on construction and on every start.

---

## 20. Appendix A: genre list

Format: `Name (bpm, meter, scale)`. Ids are slugs of the names. Full data in `docs/luna-data/genres.json`.

### Pop (53)

Pop (112, 4/4, major) · Teen Pop (120, 4/4, major) · Bubblegum Pop (128, 4/4, major) · Power Pop (136, 4/4, major) · Britpop (118, 4/4, mixolydian) · Soft Rock (98, 4/4, major) · Adult Contemporary (84, 4/4, major) · Piano Ballad (68, 4/4, major) · Power Ballad (66, 4/4, major) · Singer-Songwriter (92, 4/4, major) · Dark Pop (96, 4/4, minor) · Electropop (122, 4/4, minor) · Synth-Pop (118, 4/4, minor) · New Wave (132, 4/4, minor) · Italo Disco (120, 4/4, minor) · Hi-NRG (128, 4/4, minor) · Dance-Pop (124, 4/4, minor) · Europop (130, 4/4, minor) · Eurodance (138, 4/4, minor) · Tropical Pop (104, 4/4, minor) · Hyperpop (160, 4/4, major) · Bedroom Pop (92, 4/4, major) · Dream Pop (92, 4/4, lydian) · Chamber Pop (96, 4/4, major) · Baroque Pop (104, 4/4, major) · Sunshine Pop (116, 4/4, major) · Yacht Rock (100, 4/4, major) · Sophisti-Pop (108, 4/4, major) · City Pop (112, 4/4, major) · J-Pop (132, 4/4, major) · Anime Opening (168, 4/4, major) · Idol Pop (144, 4/4, major) · Vocaloid (172, 4/4, major) · Kawaii Future Bass (150, 4/4, major) · K-Pop (118, 4/4, minor) · K-Ballad (70, 4/4, major) · C-Pop (80, 4/4, major pentatonic) · Mandopop (76, 4/4, major pentatonic) · Cantopop (88, 4/4, major pentatonic) · Schlager (124, 4/4, major) · Chanson (112, 3/4, major) · Musical Theatre (108, 4/4, major) · Disney Ballad (74, 4/4, major) · Christmas (108, 12/8, major) · Lullaby (64, 4/4, major) · Nursery Rhyme (110, 4/4, major pentatonic) · Doo-Wop (76, 12/8, major) · Brill Building (96, 12/8, major) · Girl Group (126, 4/4, major) · Bubblegum Bass (140, 4/4, major) · Indie Pop (116, 4/4, major) · Twee Pop (128, 4/4, major) · Jangle Pop (132, 4/4, major)

### Rock (51)

Rock (122, 4/4, mixolydian) · Classic Rock (118, 4/4, mixolydian) · Rock and Roll (168, 12/8, major blues) · Rockabilly (184, 12/8, major blues) · Surf Rock (160, 4/4, harmonic minor) · Spaghetti Western (108, 4/4, harmonic minor) · Garage Rock (144, 4/4, mixolydian) · Psychedelic Rock (104, 4/4, mixolydian) · Acid Rock (112, 4/4, dorian) · Blues Rock (116, 12/8, minor blues) · Southern Rock (112, 4/4, major blues) · Heartland Rock (128, 4/4, major) · Arena Rock (124, 4/4, major) · Glam Rock (132, 12/8, mixolydian) · Hard Rock (132, 4/4, minor pentatonic) · Progressive Rock (132, 7/8, dorian) · Krautrock (148, 4/4, mixolydian) · Space Rock (104, 4/4, dorian) · Art Rock (112, 4/4, lydian) · Post-Punk (148, 4/4, minor) · Gothic Rock (132, 4/4, minor) · Darkwave (116, 4/4, minor) · Coldwave (124, 4/4, minor) · Alternative Rock (120, 4/4, major) · Indie Rock (124, 4/4, major) · Grunge (116, 4/4, minor) · Shoegaze (96, 4/4, lydian) · Noise Pop (136, 4/4, lydian) · Post-Rock (108, 4/4, lydian) · Math Rock (142, 7/8, major) · Emo (152, 4/4, major) · Midwest Emo (128, 4/4, major) · Pop Punk (168, 4/4, major) · Punk Rock (176, 4/4, major) · Hardcore Punk (200, 4/4, minor) · Skate Punk (190, 4/4, major) · Oi! (150, 4/4, major) · Ska Punk (176, 4/4, major) · Folk Punk (160, 4/4, major) · Celtic Punk (164, 4/4, dorian) · Riot Grrrl (164, 4/4, major) · Stoner Rock (96, 4/4, minor blues) · Desert Rock (108, 4/4, phrygian) · Funk Rock (108, 4/4, dorian) · Rap Rock (96, 4/4, minor) · Nu Metal (100, 4/4, minor) · Britpop Ballad (80, 4/4, major) · Roots Rock (120, 4/4, major pentatonic) · Jam Band (112, 4/4, mixolydian) · Latin Rock (116, 4/4, dorian) · Garage Punk (172, 4/4, mixolydian)

### Metal (26)

Heavy Metal (138, 4/4, minor) · NWOBHM (152, 4/4, minor) · Thrash Metal (190, 4/4, minor) · Speed Metal (200, 4/4, minor) · Power Metal (170, 4/4, harmonic minor) · Symphonic Metal (140, 4/4, harmonic minor) · Neoclassical Metal (160, 4/4, harmonic minor) · Progressive Metal (132, 7/8, phrygian dominant) · Djent (124, 4/4, phrygian) · Death Metal (200, 4/4, locrian) · Melodic Death Metal (176, 4/4, harmonic minor) · Black Metal (190, 4/4, minor) · Atmospheric Black Metal (150, 4/4, minor) · Grindcore (220, 4/4, phrygian) · Doom Metal (62, 4/4, phrygian) · Sludge Metal (76, 4/4, minor blues) · Drone Metal (50, 4/4, phrygian) · Stoner Metal (88, 4/4, minor blues) · Gothic Metal (96, 4/4, harmonic minor) · Folk Metal (150, 4/4, dorian) · Viking Metal (120, 4/4, minor) · Metalcore (160, 4/4, minor) · Deathcore (130, 4/4, locrian) · Industrial Metal (120, 4/4, minor) · Glam Metal (136, 4/4, major) · Post-Metal (84, 4/4, minor)

### Blues (12)

Blues (100, 12/8, minor blues) · Delta Blues (84, 12/8, minor blues) · Chicago Blues (112, 12/8, minor blues) · Texas Blues (124, 12/8, minor blues) · Jump Blues (168, 12/8, minor blues) · Boogie-Woogie (160, 12/8, major blues) · Slow Blues (62, 12/8, minor blues) · Soul Blues (72, 12/8, minor blues) · Piedmont Blues (108, 4/4, major blues) · Swamp Blues (80, 12/8, minor blues) · Rhythm and Blues (132, 12/8, minor blues) · Zydeco (150, 12/8, major blues)

### Country (19)

Country (112, 4/4, major pentatonic) · Classic Country (104, 4/4, major pentatonic) · Honky-Tonk (124, 4/4, major pentatonic) · Outlaw Country (108, 4/4, mixolydian) · Bakersfield Sound (132, 4/4, major pentatonic) · Country Pop (104, 4/4, major) · Country Rock (116, 4/4, major pentatonic) · Americana (96, 4/4, major) · Alt-Country (104, 4/4, major) · Bluegrass (150, 4/4, major pentatonic) · Newgrass (136, 4/4, major pentatonic) · Old-Time (124, 4/4, mixolydian) · Western Swing (150, 12/8, major pentatonic) · Cowboy Ballad (96, 3/4, major) · Country Waltz (108, 3/4, major) · Truck-Driving Country (140, 4/4, major pentatonic) · Nashville Sound (96, 4/4, major pentatonic) · Cajun (132, 3/4, major) · Tex-Mex (128, 4/4, major)

### Folk (30)

Folk (100, 4/4, major) · Indie Folk (96, 4/4, major) · Contemporary Folk (104, 4/4, major) · Appalachian Folk (108, 4/4, dorian) · Protest Folk (112, 4/4, major) · Sea Shanty (104, 6/8, dorian) · Celtic (116, 6/8, dorian) · Irish Jig (120, 6/8, major) · Irish Reel (116, 4/4, dorian) · Scottish Highland (96, 4/4, mixolydian) · Breton Folk (108, 6/8, dorian) · Nordic Folk (92, 6/8, dorian) · Medieval (100, 6/8, dorian) · Renaissance (92, 4/4, dorian) · Polka (120, 4/4, major) · Oktoberfest Oompah (112, 4/4, major) · Waltz (138, 3/4, major) · Viennese Waltz (174, 3/4, major) · Musette (150, 3/4, major) · Fado (84, 4/4, harmonic minor) · Rebetiko (108, 4/4, phrygian dominant) · Balkan Brass (160, 7/8, phrygian dominant) · Bulgarian Folk (168, 7/8, phrygian dominant) · Klezmer (132, 4/4, phrygian dominant) · Romani Jazz (190, 12/8, harmonic minor) · Russian Folk (120, 4/4, harmonic minor) · Italian Tarantella (150, 6/8, harmonic minor) · Hawaiian (88, 4/4, major pentatonic) · Yodel Folk (108, 4/4, major) · Skiffle (160, 4/4, major pentatonic)

### Jazz (32)

Swing (140, 12/8, bebop major) · Big Band (160, 12/8, bebop major) · Bebop (220, 12/8, bebop) · Hard Bop (176, 12/8, dorian) · Cool Jazz (120, 12/8, major) · Modal Jazz (132, 12/8, dorian) · Jazz Ballad (62, 12/8, bebop major) · Jazz Waltz (150, 3/4, major) · Take Five Jazz (168, 5/4, dorian) · Vocal Jazz (112, 12/8, bebop major) · Jazz Trio (132, 12/8, bebop major) · Gypsy Jazz (200, 12/8, harmonic minor) · Dixieland (190, 12/8, major) · Ragtime (104, 4/4, major) · Stride Piano (132, 4/4, major) · New Orleans Second Line (112, 4/4, major) · Latin Jazz (110, 4/4, dorian) · Afro-Cuban Jazz (120, 12/8, dorian) · Soul Jazz (108, 4/4, dorian) · Organ Trio (132, 12/8, minor blues) · Jazz Fusion (112, 4/4, dorian) · Jazz-Funk (104, 4/4, dorian) · Smooth Jazz (92, 4/4, major) · Acid Jazz (110, 4/4, dorian) · Nu Jazz (108, 4/4, dorian) · Spiritual Jazz (104, 12/8, dorian) · Free Jazz (180, 12/8, chromatic) · Ethio-Jazz (100, 12/8, minor six pentatonic) · Lounge (104, 4/4, major) · Exotica (96, 4/4, lydian) · Jazz Noir (66, 12/8, dorian) · Electro Swing (126, 4/4, harmonic minor)

### Soul & Funk (28)

Soul (104, 4/4, major) · Motown (120, 4/4, major) · Northern Soul (132, 4/4, major) · Southern Soul (92, 12/8, major) · Philly Soul (108, 4/4, major) · Psychedelic Soul (96, 4/4, dorian) · Quiet Storm (72, 4/4, dorian) · Neo-Soul (84, 4/4, dorian) · Contemporary R&B (90, 4/4, dorian) · Alternative R&B (78, 4/4, minor) · New Jack Swing (108, 4/4, dorian) · Slow Jam (64, 4/4, dorian) · Funk (106, 4/4, dorian) · P-Funk (100, 4/4, dorian) · Go-Go (96, 4/4, dorian) · Boogie (112, 4/4, dorian) · Electro-Funk (112, 4/4, dorian) · Minneapolis Sound (120, 4/4, dorian) · Disco (118, 4/4, dorian) · Nu-Disco (116, 4/4, dorian) · Euro Disco (124, 4/4, minor) · Space Disco (110, 4/4, dorian) · Gospel (96, 12/8, major) · Contemporary Gospel (100, 4/4, major) · Spiritual (72, 12/8, major) · Praise and Worship (76, 4/4, major) · Blue-Eyed Soul (100, 4/4, major) · Funk Carioca Soul (100, 4/4, dorian)

### Hip-Hop (33)

Boom Bap (90, 4/4, minor pentatonic) · East Coast Hip-Hop (92, 4/4, minor pentatonic) · West Coast G-Funk (94, 4/4, dorian) · Jazz Rap (92, 4/4, dorian) · Conscious Hip-Hop (88, 4/4, dorian) · Old-School Hip-Hop (104, 4/4, dorian) · Chopped and Screwed (64, 4/4, minor pentatonic) · Memphis Rap (130, 4/4, phrygian) · Dirty South (150, 4/4, harmonic minor) · Crunk (150, 4/4, harmonic minor) · Trap (140, 4/4, harmonic minor) · Melodic Trap (146, 4/4, minor) · Cloud Rap (130, 4/4, lydian) · Emo Rap (150, 4/4, minor) · Phonk (136, 4/4, phrygian) · Drift Phonk (150, 4/4, phrygian) · Rage (156, 4/4, minor) · Plugg (150, 4/4, major) · UK Drill (142, 4/4, harmonic minor) · NY Drill (146, 4/4, harmonic minor) · Chicago Drill (134, 4/4, harmonic minor) · Grime (140, 4/4, phrygian) · Lo-Fi Hip-Hop (78, 4/4, dorian) · Chillhop (86, 4/4, dorian) · Jazzhop (82, 4/4, dorian) · Instrumental Hip-Hop (86, 4/4, minor) · Trip-Hop (84, 4/4, minor) · Abstract Hip-Hop (94, 4/4, lydian) · Hyphy (100, 4/4, harmonic minor) · Bounce (100, 4/4, dorian) · Miami Bass (128, 4/4, harmonic minor) · Latin Trap (140, 4/4, harmonic minor) · Afro Trap (120, 4/4, minor)

### House (28)

House (124, 4/4, dorian) · Chicago House (122, 4/4, dorian) · Deep House (120, 4/4, dorian) · Piano House (124, 4/4, major) · Acid House (124, 4/4, phrygian) · Tech House (126, 4/4, dorian) · Progressive House (126, 4/4, minor) · Electro House (128, 4/4, minor) · Big Room (128, 4/4, minor) · Future House (126, 4/4, dorian) · Bass House (128, 4/4, phrygian) · Tropical House (108, 4/4, major pentatonic) · Melodic House (122, 4/4, minor) · Organic House (118, 4/4, dorian) · Afro House (122, 4/4, dorian) · Latin House (126, 4/4, dorian) · Soulful House (122, 4/4, dorian) · Gospel House (124, 4/4, major) · Disco House (124, 4/4, dorian) · French House (122, 4/4, dorian) · Italo House (122, 4/4, major) · Lo-Fi House (118, 4/4, dorian) · Microhouse (124, 4/4, dorian) · Garage House (122, 4/4, major) · Slap House (124, 4/4, minor) · Hard House (148, 4/4, dorian) · Jackin House (126, 4/4, dorian) · Ballroom Vogue (130, 4/4, dorian)

### Techno (17)

Techno (132, 4/4, phrygian) · Detroit Techno (128, 4/4, dorian) · Minimal Techno (126, 4/4, phrygian) · Acid Techno (138, 4/4, phrygian) · Dub Techno (122, 4/4, dorian) · Hard Techno (150, 4/4, phrygian) · Industrial Techno (140, 4/4, locrian) · Melodic Techno (124, 4/4, minor) · Peak-Time Techno (134, 4/4, phrygian) · Hypnotic Techno (132, 4/4, phrygian) · Ambient Techno (118, 4/4, lydian) · EBM (122, 4/4, phrygian) · Industrial (112, 4/4, locrian) · Hardstyle (150, 4/4, minor) · Gabber (180, 4/4, phrygian) · Happy Hardcore (170, 4/4, major) · Schranz (155, 4/4, phrygian)

### Trance (11)

Trance (138, 4/4, minor) · Uplifting Trance (138, 4/4, minor) · Progressive Trance (132, 4/4, minor) · Psytrance (145, 4/4, phrygian dominant) · Goa Trance (142, 4/4, phrygian dominant) · Vocal Trance (136, 4/4, minor) · Tech Trance (138, 4/4, minor) · Hard Trance (145, 4/4, minor) · Balearic (108, 4/4, major) · Dream Trance (134, 4/4, minor) · Eurotrance (140, 4/4, minor)

### Bass Music (33)

Drum and Bass (174, 4/4, minor) · Liquid Drum and Bass (172, 4/4, dorian) · Neurofunk (174, 4/4, phrygian) · Jump-Up (175, 4/4, minor blues) · Jungle (165, 4/4, minor) · Ragga Jungle (168, 4/4, minor) · Atmospheric Drum and Bass (168, 4/4, lydian) · Halftime Bass (170, 4/4, minor) · Breakcore (200, 4/4, harmonic minor) · Dubstep (140, 4/4, phrygian) · Brostep (150, 4/4, minor) · Deep Dubstep (140, 4/4, phrygian) · Riddim (145, 4/4, phrygian) · Melodic Dubstep (150, 4/4, major) · Future Bass (150, 4/4, major) · Wave (130, 4/4, minor) · UK Garage (132, 4/4, dorian) · 2-Step (134, 4/4, dorian) · Speed Garage (136, 4/4, dorian) · Bassline (138, 4/4, dorian) · Future Garage (130, 4/4, lydian) · UK Funky (130, 4/4, dorian) · Breakbeat (132, 4/4, minor) · Big Beat (126, 4/4, minor) · Nu Skool Breaks (134, 4/4, minor) · Florida Breaks (130, 4/4, minor) · Baltimore Club (130, 4/4, minor) · Jersey Club (140, 4/4, minor) · Footwork (160, 4/4, minor) · Juke (160, 4/4, minor) · Moombahton (108, 4/4, minor) · Trap EDM (140, 4/4, minor) · Hardwave (140, 4/4, minor)

### Electronic (29)

Electro (126, 4/4, minor) · Electroclash (128, 4/4, minor) · Synthwave (100, 4/4, minor) · Outrun (112, 4/4, minor) · Darksynth (108, 4/4, phrygian) · Chillwave (92, 4/4, major) · Vaporwave (76, 4/4, major) · Future Funk (120, 4/4, major) · Italo Synth (118, 4/4, minor) · Kosmische (110, 4/4, lydian) · Berlin School (120, 4/4, minor) · Synth Fantasy (90, 4/4, dorian) · IDM (128, 4/4, lydian) · Glitch (110, 4/4, lydian) · Glitch Hop (104, 4/4, minor) · Braindance (150, 4/4, lydian) · Folktronica (104, 4/4, major pentatonic) · Chiptune (150, 4/4, major) · 8-Bit Adventure (138, 4/4, minor) · Bitpop (128, 4/4, major) · Video Game Boss (172, 4/4, harmonic minor) · JRPG Town (108, 4/4, major) · JRPG Battle (164, 4/4, harmonic minor) · Complextro (128, 4/4, minor) · Electronica (116, 4/4, lydian) · Downtempo (92, 4/4, dorian) · Chillout (96, 4/4, major) · Psybient (100, 4/4, phrygian dominant) · Witch House (110, 4/4, phrygian)

### Ambient (12)

Ambient (70, 4/4, lydian) · Dark Ambient (60, 4/4, phrygian) · Drone (50, 4/4, dorian) · Space Ambient (60, 4/4, lydian) · New Age (76, 4/4, major pentatonic) · Meditation (56, 4/4, major pentatonic) · Healing Bowls (54, 4/4, major pentatonic) · Ambient Piano (66, 4/4, lydian) · Modern Classical (72, 4/4, major) · Ambient Guitar (68, 4/4, lydian) · Sleep Music (52, 4/4, lydian) · Nature Ambient (62, 4/4, major pentatonic)

### Reggae (10)

Roots Reggae (76, 4/4, major) · Rocksteady (84, 4/4, major) · Lovers Rock (80, 4/4, major) · Dub (72, 4/4, minor) · Ska (150, 4/4, major) · Two-Tone (160, 4/4, major) · Dancehall (98, 4/4, minor) · Ragga (104, 4/4, minor) · Reggae Fusion (92, 4/4, major) · Mento (108, 4/4, major)

### Latin (44)

Reggaeton (94, 4/4, minor) · Latin Pop (100, 4/4, major) · Dembow (118, 4/4, minor) · Perreo (96, 4/4, minor) · Salsa (96, 4/4, dorian) · Son Cubano (88, 4/4, dorian) · Mambo (104, 4/4, dorian) · Cha-Cha-Cha (116, 4/4, dorian) · Rumba (100, 4/4, dorian) · Timba (108, 4/4, dorian) · Bolero (84, 4/4, harmonic minor) · Latin Boogaloo (112, 4/4, dorian) · Merengue (150, 4/4, dorian) · Bachata (128, 4/4, minor) · Cumbia (92, 4/4, minor) · Cumbia Villera (96, 4/4, minor) · Vallenato (108, 4/4, major) · Norteno (116, 4/4, major) · Banda (124, 4/4, major) · Mariachi (126, 3/4, major) · Ranchera (112, 3/4, major) · Corrido (132, 3/4, major) · Corridos Tumbados (104, 3/4, minor) · Son Jarocho (132, 6/8, major) · Bossa Nova (132, 4/4, major) · Samba (104, 4/4, major) · Pagode (96, 4/4, major) · MPB (104, 4/4, major) · Tropicalia (116, 4/4, mixolydian) · Forro (124, 4/4, mixolydian) · Choro (112, 4/4, major) · Baile Funk (130, 4/4, minor) · Sertanejo (120, 4/4, major) · Axe (128, 4/4, major) · Tango (122, 4/4, harmonic minor) · Tango Nuevo (116, 4/4, harmonic minor) · Milonga (100, 4/4, harmonic minor) · Flamenco (150, 12/8, phrygian dominant) · Rumba Flamenca (112, 4/4, phrygian dominant) · Flamenco Pop (100, 4/4, phrygian dominant) · Andean Folk (100, 4/4, minor pentatonic) · Nueva Cancion (96, 4/4, minor) · Peruvian Vals (120, 3/4, harmonic minor) · Latin Ballad (72, 4/4, harmonic minor)

### Caribbean (6)

Soca (124, 4/4, major) · Calypso (108, 4/4, major) · Steelpan (116, 4/4, major) · Zouk (120, 4/4, minor) · Kompa (112, 4/4, minor) · Bouyon (150, 4/4, major)

### African (24)

Afrobeat (108, 4/4, dorian) · Afrobeats (104, 4/4, minor) · Afropop (108, 4/4, major) · Afroswing (100, 4/4, minor) · Alte (96, 4/4, dorian) · Amapiano (112, 4/4, dorian) · Gqom (124, 4/4, phrygian) · Kwaito (108, 4/4, dorian) · Highlife (118, 4/4, major) · Juju (112, 4/4, major) · Soukous (132, 4/4, major) · Congolese Rumba (104, 4/4, major) · Mbalax (124, 12/8, minor pentatonic) · Desert Blues (96, 12/8, minor pentatonic) · Gnawa (104, 12/8, minor pentatonic) · Mbira (112, 12/8, major pentatonic) · Kora Griot (100, 12/8, major) · Marrabenta (124, 4/4, major) · Bongo Flava (100, 4/4, minor) · Coupe-Decale (124, 4/4, major) · Kuduro (136, 4/4, minor) · Township Jive (128, 4/4, major) · Isicathamiya (84, 12/8, major) · Ethiopian Tizita (88, 12/8, major pentatonic)

### Middle East (13)

Arabic Pop (104, 4/4, harmonic minor) · Arabic Classical (84, 4/4, double harmonic major) · Rai (112, 4/4, phrygian dominant) · Dabke (124, 4/4, double harmonic major) · Mahraganat (130, 4/4, double harmonic major) · Turkish Folk (132, 7/8, double harmonic major) · Arabesque (96, 4/4, harmonic minor) · Persian Classical (80, 4/4, persian) · Persian Pop (110, 6/8, harmonic minor) · Israeli Folk (124, 4/4, harmonic minor) · Sufi Devotional (92, 4/4, phrygian) · Andalusi (96, 4/4, phrygian dominant) · Belly Dance (116, 4/4, double harmonic major)

### South Asia (15)

Hindustani Classical (84, 4/4, kafi raga) · Carnatic (96, 4/4, double harmonic major) · Raga Bhairav (72, 4/4, double harmonic major) · Raga Yaman (80, 4/4, lydian) · Raga Todi (70, 4/4, todi raga) · Raga Purvi (76, 4/4, purvi raga) · Raga Malkauns (68, 4/4, malkos raga) · Bollywood (112, 4/4, harmonic minor) · Filmi Ballad (80, 4/4, harmonic minor) · Bhangra (104, 4/4, mixolydian) · Qawwali (100, 4/4, dorian) · Ghazal (72, 4/4, harmonic minor) · Indian Fusion (108, 4/4, phrygian dominant) · Desi Hip-Hop (94, 4/4, harmonic minor) · Baul Folk (104, 4/4, mixolydian)

### Asia Pacific (25)

Chinese Traditional (84, 4/4, major pentatonic) · Guzheng Solo (76, 4/4, major pentatonic) · Erhu Ballad (68, 4/4, major pentatonic) · Chinese Opera (116, 4/4, major pentatonic) · Gufeng (92, 4/4, major pentatonic) · Japanese Traditional (72, 4/4, hirajoshi) · Koto and Shakuhachi (66, 4/4, in-sen) · Shamisen Folk (126, 4/4, iwato) · Enka (76, 4/4, kumoijoshi) · Okinawan Folk (108, 4/4, ritusen) · Korean Traditional (80, 12/8, minor pentatonic) · Trot (124, 4/4, minor pentatonic) · Mongolian Steppe (96, 4/4, minor pentatonic) · Tibetan Chant (54, 4/4, minor pentatonic) · Gamelan (96, 4/4, pelog) · Balinese Kecak (132, 4/4, balinese) · Javanese Court (72, 4/4, pelog) · Thai Classical (100, 4/4, major pentatonic) · Luk Thung (108, 4/4, major pentatonic) · Vietnamese Folk (88, 4/4, vietnamese 1) · Dangdut (116, 4/4, harmonic minor) · Kulintang (112, 4/4, minor pentatonic) · Pinoy Ballad (72, 4/4, major) · Aboriginal Dreamtime (76, 4/4, minor pentatonic) · Polynesian Chant (100, 12/8, major pentatonic)

### Classical (26)

Classical (104, 4/4, major) · Baroque (96, 4/4, harmonic minor) · Baroque Fugue (88, 4/4, harmonic minor) · Harpsichord Suite (112, 4/4, major) · Classical Sonata (120, 4/4, major) · String Quartet (100, 4/4, major) · Romantic Piano (68, 4/4, major) · Nocturne (60, 4/4, major) · Impressionist (66, 4/4, whole tone) · Opera Aria (72, 4/4, major) · Choral (70, 4/4, major) · Gregorian Chant (60, 4/4, dorian) · Pipe Organ (76, 4/4, harmonic minor) · Symphony (112, 4/4, major) · Minimalism (126, 4/4, lydian) · Post-Minimalism (112, 4/4, minor) · Neoclassical (84, 4/4, minor) · Chamber Music (96, 4/4, major) · Classical Guitar (92, 4/4, major) · Harp Solo (80, 4/4, major) · Music Box (100, 4/4, major) · Military March (116, 4/4, major) · Brass Band (108, 4/4, major) · Circus March (152, 4/4, harmonic minor) · Hymn (76, 4/4, major) · Serialism (72, 4/4, chromatic)

### Screen (20)

Cinematic (92, 4/4, minor) · Epic Trailer (100, 4/4, minor) · Film Noir (72, 12/8, dorian) · Spy Thriller (132, 12/8, harmonic minor) · Western Score (104, 4/4, mixolydian) · Fantasy Adventure (120, 4/4, dorian) · Horror Score (66, 4/4, half-whole diminished) · Sci-Fi Score (84, 4/4, lydian) · Romantic Drama (70, 4/4, major) · Action Chase (150, 4/4, minor) · Heist Funk (112, 4/4, dorian) · Cartoon Chase (184, 4/4, major) · Pirate Adventure (132, 6/8, harmonic minor) · Space Opera (108, 4/4, lydian) · Nature Documentary (104, 4/4, lydian) · Elevator Music (108, 4/4, major) · Game Show (132, 4/4, major) · News Theme (124, 4/4, major) · Retro Arcade (160, 4/4, major) · Carnival Calliope (168, 3/4, major)

---

## 21. Appendix B: instruments and kits

| Category | Presets (id: name, GM program) |
| --- | --- |
| Keys | `grand`: Grand Piano, 0; `bright`: Bright Piano, 1; `epiano`: Electric Piano, 4; `wurli`: Reed Piano, 5; `harpsi`: Harpsichord, 6; `clav`: Clavinet, 7; `celesta`: Celesta, 8; `musicbox`: Music Box, 10 |
| Mallets | `vibes`: Vibraphone, 11; `marimba`: Marimba, 12; `kalimba`: Kalimba, 108; `steeldrum`: Steel Pan, 114; `bell`: Bell, 14 |
| Organ | `organ`: Drawbar Organ, 16; `rockorgan`: Rock Organ, 18; `church`: Pipe Organ, 19; `accordion`: Accordion, 21; `harmonica`: Harmonica, 22 |
| Guitar | `nylon`: Nylon Guitar, 24; `steel`: Steel Guitar, 25; `jazzgtr`: Jazz Guitar, 26; `clean`: Clean Electric, 27; `muted`: Muted Guitar, 28; `overdrive`: Overdriven Guitar, 29; `dist`: Distortion Guitar, 30; `banjo`: Banjo, 105; `harp`: Harp, 46 |
| Strings | `pizz`: Pizzicato, 45; `violin`: Violin, 40; `fiddle`: Fiddle, 110; `strings`: String Section, 48; `slowstr`: Slow Strings, 49; `choir`: Choir, 52 |
| World | `sitar`: Sitar, 104; `koto`: Koto, 107; `shamisen`: Shamisen, 106; `oud`: Oud, 24; `panflute`: Pan Flute, 75; `shaku`: Shakuhachi, 77; `bagpipe`: Bagpipe, 109 |
| Bass | `upright`: Upright Bass, 32; `finger`: Finger Bass, 33; `pick`: Picked Bass, 34; `slap`: Slap Bass, 36; `fretless`: Fretless Bass, 35; `synthbass`: Synth Bass, 38; `sub`: Sub Bass, 39; `reese`: Reese Bass, 39; `acid`: Acid Line, 38; `log`: Log Drum Bass, 117 |
| Brass | `trumpet`: Trumpet, 56; `brass`: Brass Section, 61; `sax`: Saxophone, 65; `flute`: Flute, 73 |
| Synth | `square`: Square Lead, 80; `saw`: Saw Lead, 81; `supersaw`: Supersaw, 81; `pluck`: Synth Pluck, 84; `pad`: Warm Pad, 89; `glass`: Glass Pad, 88; `polysynth`: Poly Synth, 90; `synthbrass`: Synth Brass, 62; `chip`: Chip Pulse, 80 |

Kits: `acoustic` (Studio Kit), `brush` (Brush Kit), `rock` (Rock Kit), `808` (808), `909` (909), `lofi` (Dusty Kit), `latin` (Percussion).
