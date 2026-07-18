# EQ Match — Audacity Nyquist Plugins

A three-plugin suite for harmonizing the spectral (tonal) balance across sections of a recording — e.g. a podcast recorded over several days where mic position and room acoustics drifted. Analyze a reference clip whose tone you like, then match other clips to it.

## The plugins

| Plugin | Menu | Purpose |
|---|---|---|
| **EQ Match - Analyze** | Effect | Measure the selected clip's spectral balance across *N* bands (2–20) and store it as the reference. |
| **EQ Match - Compare** | Analyze | Report the per-band dB difference between the selected clip and the reference, as a label. Never alters audio. |
| **EQ Match - Apply** | Effect | Apply a multiband EQ correction to the selected clip so its balance matches the reference. |

### Workflow

1. Select a clip whose tone you want to match → run **Analyze** (6–8 bands is a good default for voice).
2. Select a target clip → run **Apply** (or press **Ctrl+R** to repeat on subsequent clips with no dialog).
3. Optionally run **Compare** first to preview the difference as a label before committing.

The reference is loudness-independent: it measures each band *relative to the clip's overall level*, so a quiet reference and a loud reference produce the same profile.

## How it works (the short version)

- **Analysis** splits the signal into *N* log-spaced bands (60 Hz–24 kHz) and measures each band's energy relative to the whole, in dB. Because both reference and target are measured identically, the arbitrary band layout cancels out — only the *difference* matters.
- **Application** corrects each band with a peaking/shelving filter. The per-band gains are **overlap-compensated** (see below) so the overlapping filters sum to the intended curve instead of piling up.

---

## Lessons learned (Nyquist / Audacity quirks)

These are the non-obvious things that cost real debugging time. If you extend this project, read these first.

### Passing data between plugin runs

- **Plain global variables do NOT persist** between plugin invocations. Each run gets a fresh interpreter environment. A variable `setf`'d in one plugin is unbound in the next.
- **Temp files are unreliable** for this: silent write failures, antivirus/timing races, and permission problems (you cannot write to `C:\` root without elevation, and Nyquist's `open` fails *silently*, returning `NIL`, rather than erroring).
- **`*SCRATCH*` is the answer.** It is the one symbol Audacity explicitly preserves between effect invocations (its value and property list survive). Store your cross-plugin state there. It resets when Audacity closes — so re-run Analyze each session.

### Ctrl+R repeats *all* control values

Audacity's "Repeat last effect" re-runs with the exact control values from the previous run. This means **any `;control` that selects a mode will get stuck** — a one-time "capture new reference" toggle would silently re-fire on every Ctrl+R. The fix: don't put mode decisions in a control widget. Decide behavior from *state* (e.g. whether `*SCRATCH*` holds a valid reference) instead. That's why capture/compare/apply are three separate plugins rather than one plugin with a mode dropdown.

### Plugin return types

- A `;type process` plugin can return **audio OR a message string, but never audio + a label together**. Returning a mixed list is an error. This is why Compare (which emits a label) is `;type analyze` and Apply (which returns audio) is `;type process`.
- Returning a **string** from a `process`/`analyze` plugin pops up a dialog — handy for status/among messages without creating a label track.
- Analyze-type plugins that return a list of `(start end "text")` tuples create label tracks.

### There is no "button" widget

Nyquist control types are limited to: int/float sliders, int/float text boxes, string, choice (dropdown), time, and file. **There is no button.** Noise Reduction's "Get Profile" button is C++, not reproducible in Nyquist. The closest equivalent to a multi-step "collect then apply" UI is *separate plugins*.

### `FORMAT` is minimal

XLISP's `FORMAT` does **not** support Common-Lisp parameterized directives like `~,1f`. Only basics like `~a` and `~%` work. Format decimals manually (round to an integer, split into whole/fraction, assemble with `strcat`).

### `s-avg` stepsize limit

`s-avg` throws *"stepsize is too big"* if the blocksize/stepsize approaches the full clip length. To reduce a long signal to a single RMS value, **average in two stages**: first down to a manageable number of samples (cap the window ~`n/2000`, max 10000), then average that envelope down to one value.

### Read `*track*` exactly once

`*track*` behaves like a lazily-evaluated, largely single-pass stream. Reading it multiple times (e.g. once for measurement, again for filtering) can produce length drift and inconsistent results. Capture it once with `(snd-copy (to-mono *track*))` and reuse that value everywhere.

### "Not enough room to paste the selection"

This is an **Audacity behavior, not a plugin bug**. It occurs when an effect makes a clip slightly longer and the clip is butted against another with no gap. It also hits built-in effects (Filter Curve, Graphic EQ). Mitigations:
- Pin the output to the original length with `(extract-abs 0 (get-duration 1) ...)`.
- Enable Preferences → Tracks Behaviors → **"Editing a clip can move other clips."**

### Verify XLISP primitives before relying on them

Not everything you'd expect from Common Lisp is present. Confirmed available: `make-array` (1-D only — nest arrays for 2-D), `aref`, `mapcar` (requires `#'` before lambda), `*sound-srate*`. **Not guaranteed:** `sinh` (compute from `exp` via `(e^x - e^-x)/2`), scientific-notation floats like `1e-12` (write `0.000000000001`). When in doubt, test in **Tools → Nyquist Prompt** with the **Debug** button — that shows returned values and error traces directly.

---

## Lessons learned (the DSP: bands and Q)

Getting a multiband correction to sum to a *flat, accurate* result is the hard part. The path here went through several dead ends worth documenting.

### Log-spaced bands read "tilted" on flat input — that's fine

White noise (flat per Hz) measured in log-spaced bands produces a rising staircase of numbers, because each higher band is *wider in Hz* and captures more energy. This is not a bug and needs no correction: reference and target use the same bands, so it cancels.

### `eq-band` width is in octaves

Per Roger Dannenberg: `(eq-band signal hz gain width)` — `width` is the half-gain width in **octaves**. Width 2 means the half-gain points sit at `hz/2` and `hz*2` (±1 octave), where the gain is half (in dB). Bands equally log-spaced therefore share one width value.

### Filter *architecture* matters — don't mix shelves and bells naively

Evolution of the correction stage, each step fixing the last:

1. **Crude bandpass extraction** (`lowpass8`/`highpass8`, scale, add back) → bad ripple ("mountains and valleys") at crossovers from overlapping segments fighting each other.
2. **Shelves (outer) + bells (interior), stacked** → a **V-shape**: the outer shelves and the adjacent bells both lifted the extremes, double-counting them and scooping the midrange. A shelf's `hz` is only its *half-gain* point, so it keeps applying gain well into the mids — it does not stay local.
3. **All bells, uniform** → flat middle, but the extreme edges droop (a bell fades past its center; it can't hold a correction flat to the spectrum edge the way a shelf can).
4. **All bells + overlap compensation** (final) → see below.

For voice, edge droop below ~75 Hz and above ~15 kHz is acceptable — those regions are noise-dominated and barely audible, so "gracefully do nothing there" beats introducing shelf artifacts to chase them.

### The core insight: overlapping filters must be overlap-compensated

Applying each band's *raw* desired correction makes the summed response **overshoot**, because neighboring filters add their tails on top of each other. The middle bands (neighbors on both sides) overshoot most. This was the true source of the persistent ripple and tilt.

**Fix:** build an *interaction matrix* `M`, where `M[i][j]` is the response of band *j*'s unit filter at band *i*'s center, then solve `M · applied = desired` (Gaussian elimination with partial pivoting) for the gains to actually feed the filters. `M` is diagonally dominant, so it's well-conditioned and cheap for N ≤ 20. The applied gains often go *beyond* the desired values, and interior bands may even go slightly negative, to cancel neighbors' overlap.

### Model the filter shape correctly — real biquads have fat skirts

The compensation is only as good as its model of each filter's response. Modeling `eq-band` as a **Gaussian** was wrong: real RBJ biquad peaking filters have far wider skirts (~2× a Gaussian's contribution one octave out, ~10× two octaves out). With the Gaussian model, distant-band interactions were under-counted, so the correction under-compensated — producing a peak that **grew and migrated upward as band count increased** (a telltale signature: the error piles up where bands pack densest, which shifts up-spectrum with more bands).

**Fix:** build `M` from the actual **RBJ cookbook peaking-EQ biquad magnitude response**, evaluated at the true sample rate (`*sound-srate*`). With the correct model, worst-case error stays ~0.6 dB flat across *all* band counts (2–20). Applying 1-dB unit responses and scaling linearly introduces only ~0.04 dB error, so a single unit matrix suffices.

### Practical band-count guidance

- More bands = finer matching, but also more filter overlap to compensate and more chance of over-fitting to noise.
- For a specific audible bump where two widely-spaced upper bands meet, **adding bands** closes the gap more effectively than fiddling with width.
- `overlap-factor ≈ 1.2` (bell half-gain width = 1.2× band spacing) minimized voice-range ripple in simulation. With overlap compensation active, this factor mostly affects smoothness *between* centers, not overall accuracy.

---

## Known limitations / possible extensions

- **Mono only.** Stereo tracks are downmixed to mono in the output. A stereo version would process channels independently.
- **Session-scoped reference.** `*SCRATCH*` clears when Audacity closes.
- **Parametric, not convolution.** This matches with a bank of biquad filters. A true arbitrary-curve match would need an FFT/convolution approach (`snd-fft`/`snd-ifft` with overlap-add) — substantially more code, for a difference hard to hear on voice.
- **Edge behavior.** Correction fades below/above the outermost band centers rather than holding flat to 20 Hz / 24 kHz. Intentional (avoids shelf artifacts); push outer band centers outward if full-edge coverage is ever needed.
