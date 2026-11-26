## 1.4.1

- Document the audio filters, block offsets, TZX menu choices, conversion
  limits, and WAV result fields.
- Update the minimum compatible `archive` release to 4.7.1 and the test
  dependency to 1.32.0. Validate with Flutter 3.50.1 and Dart 3.14.0.

## 1.4.0

- Default PCM output to **48000 Hz**. Both WAV APIs accept optional
  `frequency: 44100` or `frequency: 48000`; other rates now raise an
  `ArgumentError`. All filters and block timings use the chosen rate.
- Fix `0x2A` Stop-if-48K parsing to consume its complete four-byte length
  field, preventing the spurious `Unexpected type 0x0` error on the next block.
- Add Direct Recording (`0x15`), CSW RLE/Z-RLE (`0x18`), Call/Return
  (`0x26`/`0x27`) and Set Signal Level (`0x2B`) rendering. CSW uses cumulative
  source timing to preserve pulse timing when resampling.
- Fix signed, relative jumps and selection offsets. Execute selection menus
  and Call sequences, support loops within calls and calls within loops, and
  reject invalid targets and runaway execution.
- Add `TzxPlaybackOptions` for selection callbacks, 48K targeting, stopping
  at tape stop markers and configurable conversion limits. By default,
  conversion continues past stops and chooses the first menu entry, reporting
  both decisions through conversion warnings.
- Fix generalized symbol phase: a default edge must not be applied twice.
  Repeated one-pulse pilot symbols now alternate correctly and same-level
  symbols prolong the preceding pulse. Preserve pilot runs and packed symbols
  in memory instead of expanding potentially enormous streams during parsing.
- Add legacy C64 ROM/turbo blocks (`0x16`/`0x17`). Consume legacy emulator
  settings (`0x34`) and snapshots (`0x40`) with warnings, and skip unknown
  length-prefixed extensions with warnings.
- Add bounded little-endian parsing, declared-length and symbol validation,
  CSW decompression/checksum limits, TZX version/glue validation, correct
  handling of typed-data slices and safe retries after parse failures.
- Correct the standard ROM header pilot count to 8063, finish pauses at low
  signal level, fix RIFF file lengths and word padding, and reduce PCM buffer
  memory use. Block offsets exclude padding; progress remains monotonic.
- Fix the example's package import and add waveform, control-flow, malformed
  input, legacy block and sample-rate regression coverage.
- Update `archive` to ^4.2.0, `test` to ^1.31.1 and dependency lockfiles to
  the latest versions compatible with the Flutter SDK.

## 1.3.1

- Fix TZX Generalized Data Block waveform generation: apply each symbol's
  start-level flag before its first pulse and emit an edge after every pulse.
  Previously the first pulse used the preceding level for some flags and its
  closing edge could be omitted, leaving subsequent pulses in the wrong phase.
  Standard-speed, turbo, pure-data, tone, and pulse-sequence blocks are
  unchanged.

## 1.3.0

- **ZX81 .p/.81 support** — `ZxTape.create()` accepts an optional `fileName`; files named `.p` or `.81` whose E_LINE system variable passes a plausibility check are recognized as `TapeType.p` and converted to the canonical ZX81 tape signal: no pilot tone, each bit a burst of 530/520 T-state pulses (4 for "0", 9 for "1") closed by a 4689 T silence gap, with 2 s of lead-in silence before the stream. The program name (derived from the file name, mapped to the ZX81 character set, bit 7 set on the last character) is encoded onto the tape before the data, so both `LOAD ""` and `LOAD "NAME"` work on the machine. Bytes past the region announced by E_LINE are treated as padding and not played. Block metadata reports a single `Program` block with the decoded name as title, followed by the usual trailing `Pause`.
- All audio filters (`bassBoost`, `none`, `sine`, `tapir`) apply to ZX81 output as well; `heuristic` resolves to `bassBoost` for .p files.

## 1.2.1

- `SineWriter` now uses midpoint sampling: the half-sine is parameterised over `(i + 0.5)/N` instead of `i/N`, so each PCM sample represents the centre of its sample interval and the zero crossings land exactly between pulse runs. Removes the explicit zero-valued boundary samples (cleaner sign transition for zero-crossing / Schmitt-style detectors) without changing pulse duration or amplitude envelope.
- Add `MeanderWriter` as a dedicated writer for `AudioFilterType.none` (sibling of `BassBoostWriter`, `SineWriter`, `TapirWriter`). Behaviour unchanged — `BinaryWriter` keeps its role as the shared base class.

## 1.2.0

- Add `AudioFilterType.sine` — harmonic-clean output that replaces every rectangular half-period with a half-sine arc of the same duration. Runs of equal-length pulses (e.g. pilot tone) become a mathematically clean sine wave, eliminating the odd-harmonic content of a square wave. Reduces speaker buzz and improves recording fidelity when writing back to magnetic tape (linear region of the B-H curve, no saturation transients at edges).
- Fix block metadata offsets in `toWavBytesWithBlocks()` for buffered audio filters (`tapir`, `sine`). Previously `TapeBlockInfo.sampleOffset` / `duration` were computed from the writer's emitted byte count, which lags behind logical sample position for filters that buffer same-level series. Now tracked via a sample counter in `WavBuilder`, accurate for all filters.
- Fix off-by-one byte at the start of every WAV produced with `tapir` or `sine` filter (phantom initial-state sample). `_seriesLen` initialization corrected; final WAV size now matches the logical sample count exactly.
- Make `flush()` idempotent in `SineWriter` and `TapirWriter`.

**Note for consumers using exhaustive `switch` expressions on `AudioFilterType`:** add a `case AudioFilterType.sine` (or a wildcard) — the new enum value is source-breaking under Dart 3 exhaustiveness checking.

## 1.1.0

- Handle corrupted TAP files with zero-length data blocks instead of crashing
- Add `warnings` field to `TapeConversionResult` — callers can check for tape corruption after conversion
- `WavBuilder` now collects warnings during WAV generation (e.g. `Block #N has empty data`)

## 1.0.1

- Fix 17 static analysis issues flagged by pub.dev (lints/core.yaml)
- Add `analysis_options.yaml` with `package:lints/core.yaml`
- Add `lints` as dev dependency

## 1.0.0

Maintained fork of [zx_tape_to_wav](https://pub.dev/packages/zx_tape_to_wav).
Includes all features from the original up to version 3.1.0:

- Generalized Data block support
- Tapir analog audio filter implementation
- Bass boost audio filter
- Null-safety
- SpeedLock 2 support

New in this release:

- `toWavBytesWithBlocks()` — returns `TapeConversionResult` with WAV bytes and a list of `TapeBlockInfo` metadata (block type, title, data length, sample offset, time offset, duration)
- `TapeBlockInfo` and `TapeConversionResult` exported from the public API

Dependencies:

- Dart SDK bumped to >=3.0.0 <4.0.0, Flutter to >=3.0.0
- `test` dependency bumped to ^1.30.0
