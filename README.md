# zx_tape_to_wav_x [![License Apache 2.0](https://img.shields.io/badge/license-Apache%20License%202.0-green.svg)](https://www.apache.org/licenses/LICENSE-2.0)

Flutter library to convert Spectrum [.TAP/.TZX](https://worldofspectrum.net/TZXformat.html) and ZX81 [.P](https://k1.spdns.de/Develop/Projects/zasm/Info/O80%20and%20P81%20Format.txt) tape images into WAV audio. Maintained fork of [zx_tape_to_wav](https://pub.dev/packages/zx_tape_to_wav) with extended TZX support and multiple audio filters.

## In Memory of Andriy S'omak

This library was created by [Andriy S'omak](https://github.com/semack), a talented developer and a passionate ZX Spectrum enthusiast. Andriy passed away on October 23, 2023, leaving behind this project and a community of people who shared his love for retro computing.

I am continuing the development and maintenance of this library in his memory.

## Usage

A simple usage example (48000 Hz by default):

```dart
import 'dart:io';

import 'package:zx_tape_to_wav_x/zx_tape_to_wav_x.dart';

void main() async {
  final input = await File('assets/roms/test.tzx').readAsBytes();
  final tape = await ZxTape.create(input);
  final wav = await tape.toWavBytes(
    progress: (percent) => print('progress => $percent'),
  );
  await File('assets/out/tzx.wav').writeAsBytes(wav);
}
```

## PCM sample rate

Both conversion methods accept the optional `frequency` parameter: `48000`
(the default) or `44100` Hz. Output is unsigned 8-bit mono PCM. The selected
rate applies to audio synthesis, WAV headers, filters and block timestamps;
it does not change tape speed.

```dart
final wav48 = await tape.toWavBytes();
final wav44 = await tape.toWavBytes(frequency: 44100);
```

Version 1.4.0 changes the previous 44100 Hz default to 48000 Hz and rejects
rates other than these two values. Existing explicit `frequency: 44100`
and `frequency: 48000` calls continue to work.

## Block metadata

Use `toWavBytesWithBlocks()` to get WAV audio together with block-level metadata (type, title, data length, time offset, duration):

```dart
final result = await tape.toWavBytesWithBlocks(frequency: 44100);
await File('out.wav').writeAsBytes(result.wavBytes);
for (final block in result.blocks) {
  print('${block.typeName}: ${block.title ?? ""} '
      '(offset: ${block.timeOffset}, duration: ${block.duration})');
}
for (final warning in result.warnings) {
  print(warning);
}
```

WAV data chunks are padded to an even byte length when necessary. That final
RIFF padding byte is not an audio sample and is excluded from block durations
and the header's data length.

## TZX compatibility

The converter handles all block IDs defined by [TZX 1.20](https://worldofspectrum.net/TZXformat.html),
plus its documented legacy blocks:

| Block IDs | Handling |
| --- | --- |
| `10`–`14` | Standard/turbo data, tones, pulse sequences and pure data |
| `15` | Direct Recording, including partial final bytes |
| `18` | CSW Recording: RLE and zlib-compressed Z-RLE, resampled from the recording's own rate |
| `19` | Generalized Data: pilot runs, packed symbols and all four level flags |
| `21`, `22` | Group names for block metadata |
| `23`–`27` | Signed jumps, loops, Call sequences and Return |
| `28` | Selection menus using the policy below |
| `20`, `2A` | Pause and stop markers using the policy below |
| `2B` | Set Signal Level |
| `30`–`33`, `35`, `5A` | Metadata and concatenated-tape glue |
| Legacy `16`, `17` | C64 ROM and turbo waveforms, including bit order, parity and framing |
| Legacy `34`, `40` | Consume emulator settings and embedded snapshots; report that these have no tape audio |

Conversion produces a finite WAV, so interactive tape decisions have explicit
defaults: stop markers generate warnings and conversion continues; selection
menus choose their first entry and report the choice. Customize these policies
with `TzxPlaybackOptions`:

```dart
final result = await tape.toWavBytesWithBlocks(
  frequency: 48000,
  tzxOptions: TzxPlaybackOptions(
    is48K: true,
    stopAtStopBlock: true, // End this WAV at the first applicable stop.
    selectBlock: (blockIndex, choices) => 0, // Zero-based menu choice.
  ),
);
```

`is48K` defaults to `false` and only affects the conditional `2A` stop.
An ordinary `20` block with zero duration applies to all machines. Generated
WAVs include the usual two-second trailing pause, also when ending at a stop.

Unknown extension blocks are skipped using their declared DWORD length and
produce a warning because their contents cannot be rendered. Invalid IDs such
as `00`, truncated payloads, invalid symbol indexes and invalid control-flow
targets fail with a `FormatException` identifying the block and/or byte offset.
TZX major versions other than 1 are rejected.

Conversion limits default to one hour of audio, one million block visits and
20 million signal operations. Raise the corresponding `TzxPlaybackOptions`
limits explicitly for a known larger recording. CSW decompression is additionally
bounded by its declared pulse count and a 64 MiB decoded-data limit.

## Contribute

Contributions are welcome! Please open an [Issue](https://github.com/d00rsfan/zx_tape_to_wav/issues) or submit a Pull Request.

For questions, bug reports, or feature requests, reach out through [GitHub Issues](https://github.com/d00rsfan/zx_tape_to_wav/issues).

## Thanks

- [Sergey Kireev](https://github.com/psk7) for the help on the WAV builder;
- [Mikie](https://www.alessandrogrussu.it/tapir/index.html) for his Tapir audio post-processing implementation;
- To everyone who contributes to keeping this project alive.
