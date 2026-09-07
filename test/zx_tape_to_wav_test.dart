import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zx_tape_to_wav_x/zx_tape_to_wav_x.dart';

/// Builds a synthetic ZX81 .p image: [totalLen] bytes of a deterministic
/// pattern with the E_LINE system variable (file offset 11, little-endian)
/// claiming a region of [eLineLen] bytes (defaults to the whole file).
Uint8List buildPFile(int totalLen, {int? eLineLen}) {
  var bytes = Uint8List(totalLen);
  for (var i = 0; i < totalLen; i++) {
    bytes[i] = (i * 37 + 1) & 0xff;
  }
  var eLine = 0x4009 + (eLineLen ?? totalLen);
  bytes[11] = eLine & 0xff;
  bytes[12] = (eLine >> 8) & 0xff;
  return bytes;
}

/// Decodes ZX81 tape audio (8-bit unsigned PCM, produced with
/// AudioFilterType.none) back into bits by counting pulses per bit: a run
/// of low samples longer than [bitEndLowRun] terminates a bit, 4 pulses
/// decode to 0 and 9 to 1. Returns the packed bytes and asserts the pulse
/// counts and framing are exactly canonical along the way.
List<int> decodeZx81Wav(Uint8List wav) {
  var samples = wav.sublist(44);
  // In-bit lows are ~520 T (~7 samples at 44.1 kHz); the low closing a bit
  // lasts ~4689 T (~59 samples). Anything longer than ~590 us ends a bit.
  const bitEndLowRun = 26;
  var bits = <int>[];
  var pulseCount = 0;
  var lowRun = 0;
  var wasHigh = false;
  void closeBit() {
    expect(pulseCount == 4 || pulseCount == 9, true,
        reason: 'bit must consist of 4 or 9 pulses, got $pulseCount');
    bits.add(pulseCount == 9 ? 1 : 0);
    pulseCount = 0;
  }

  for (var s in samples) {
    var high = s >= 128;
    if (high) {
      if (!wasHigh) {
        if (lowRun >= bitEndLowRun && pulseCount > 0) closeBit();
        pulseCount++;
      }
      lowRun = 0;
    } else {
      lowRun++;
    }
    wasHigh = high;
  }
  if (pulseCount > 0) closeBit();

  expect(bits.length % 8, 0, reason: 'bit stream must frame into bytes');
  var bytes = <int>[];
  for (var i = 0; i < bits.length; i += 8) {
    var b = 0;
    for (var j = 0; j < 8; j++) {
      b = (b << 1) | bits[i + j];
    }
    bytes.add(b);
  }
  return bytes;
}

void main() async {
  test('test tzx conversion', () async {
    await new File('example/assets/roms/test.tzx').readAsBytes().then((input) =>
        ZxTape.create(input)
            .then((tape) => tape.toWavBytes(
                audioFilterType: AudioFilterType.none,
                frequency: 44100,
                progress: (percents) {
                  print('progress => $percents');
                }))
            .then((output) =>
                new File('example/assets/out/tzx.wav').writeAsBytes(output)));
  });
  test('test tap conversion', () async {
    await new File('example/assets/roms/test.tap').readAsBytes().then((input) =>
        ZxTape.create(input)
            .then((tape) => tape.toWavBytes(
                frequency: 44100,
                audioFilterType: AudioFilterType.heuristic,
                progress: (percents) {
                  print('progress => $percents');
                }))
            .then((output) =>
                new File('example/assets/out/tap.wav').writeAsBytes(output)));
  });

  test('test tap sine conversion', () async {
    var input = await File('example/assets/roms/test.tap').readAsBytes();
    var tape = await ZxTape.create(input);
    var output = await tape.toWavBytes(
      audioFilterType: AudioFilterType.sine,
      frequency: 44100,
    );
    await File('example/assets/out/tap_sine.wav').writeAsBytes(output);
    expect(output.length, greaterThan(44));
  });

  test('block info offsets are accurate for buffered writers', () async {
    var input = await File('example/assets/roms/test.tap').readAsBytes();
    for (var filter in [
      AudioFilterType.bassBoost,
      AudioFilterType.sine,
      AudioFilterType.tapir,
    ]) {
      var tape = await ZxTape.create(input);
      var result = await tape.toWavBytesWithBlocks(
        frequency: 44100,
        audioFilterType: filter,
      );
      var totalAudioSamples = ByteData.sublistView(result.wavBytes)
          .getUint32(40, Endian.little);

      expect(result.blocks.first.sampleOffset, 0,
          reason: '$filter: first block must start at 0');

      // Blocks must be contiguous: each block's reconstructed end equals
      // next block's start, and the last block's end equals total audio.
      for (var i = 0; i < result.blocks.length; i++) {
        var b = result.blocks[i];
        var durSamples =
            (b.duration.inMicroseconds * 44100 / 1000000).round();
        var nextStart = i + 1 < result.blocks.length
            ? result.blocks[i + 1].sampleOffset
            : totalAudioSamples;
        expect(b.sampleOffset + durSamples, equals(nextStart),
            reason:
                '$filter: block $i end (offset+duration) must equal next block start (or total samples for last)');
      }
    }
  });

  test('zx81 .p round-trip: name and data decode back from the WAV', () async {
    var input = buildPFile(160);
    var tape = await ZxTape.create(input, fileName: 'TEST.P');
    expect(tape.tapeType, TapeType.p);

    var result = await tape.toWavBytesWithBlocks(
      frequency: 44100,
      audioFilterType: AudioFilterType.none,
    );

    expect(result.blocks.length, 2);
    var program = result.blocks.first;
    expect(program.typeName, 'Program');
    expect(program.title, 'TEST');
    expect(program.isHeader, true);
    expect(program.dataLength, 160);
    expect(result.blocks.last.typeName, 'Pause');
    expect(result.warnings, isEmpty);

    // 'TEST' in ZX81 codes, bit 7 set on the last character.
    var expected = <int>[0x39, 0x2a, 0x38, 0xb9, ...input];
    expect(decodeZx81Wav(result.wavBytes), expected);

    // 2 s lead-in silence: the first pulse's leading low edge (~520 T) puts
    // the first high sample just after 88200.
    var samples = result.wavBytes.sublist(44);
    var firstHigh = samples.indexWhere((s) => s >= 128);
    expect(firstHigh - 88200, inInclusiveRange(4, 9));

    // 2 s trailing pause after the last pulse (plus the ~4169 T bit gap).
    var lastHigh = samples.lastIndexWhere((s) => s >= 128);
    expect(samples.length - 1 - lastHigh, greaterThanOrEqualTo(88200));
    expect(samples.length - 1 - lastHigh, lessThan(88500));
  });

  test('zx81 .p converts under every audio filter with contiguous blocks',
      () async {
    var input = buildPFile(160);
    for (var filter in [
      AudioFilterType.bassBoost,
      AudioFilterType.none,
      AudioFilterType.sine,
      AudioFilterType.tapir,
    ]) {
      var tape = await ZxTape.create(input, fileName: 'test.p');
      var result = await tape.toWavBytesWithBlocks(
        frequency: 44100,
        audioFilterType: filter,
      );
      var totalAudioSamples = ByteData.sublistView(result.wavBytes)
          .getUint32(40, Endian.little);
      expect(result.blocks.first.sampleOffset, 0,
          reason: '$filter: first block must start at 0');
      for (var i = 0; i < result.blocks.length; i++) {
        var b = result.blocks[i];
        var durSamples = (b.duration.inMicroseconds * 44100 / 1000000).round();
        var nextStart = i + 1 < result.blocks.length
            ? result.blocks[i + 1].sampleOffset
            : totalAudioSamples;
        expect(b.sampleOffset + durSamples, equals(nextStart),
            reason: '$filter: block $i end must equal next block start');
      }
    }
  });

  test('zx81 .p: bytes past the E_LINE region are padding and not played',
      () async {
    var input = buildPFile(200, eLineLen: 160);
    var tape = await ZxTape.create(input, fileName: 'padded.81');
    expect(tape.tapeType, TapeType.p);

    var result = await tape.toWavBytesWithBlocks(
      frequency: 44100,
      audioFilterType: AudioFilterType.none,
    );
    expect(result.blocks.first.dataLength, 160);

    var decoded = decodeZx81Wav(result.wavBytes);
    // name ('PADDED' = 6 chars) + truncated data
    expect(decoded.length, 6 + 160);
    expect(decoded.sublist(6), input.sublist(0, 160));
  });

  test('zx81 .p: implausible files are not recognized', () async {
    // E_LINE announces a region larger than the file (truncated dump).
    var truncated = await ZxTape.create(buildPFile(160, eLineLen: 300),
        fileName: 'bad.p');
    expect(truncated.tapeType, TapeType.unknown);

    // Too short to even hold the system variables area.
    var tiny = await ZxTape.create(buildPFile(50), fileName: 'tiny.p');
    expect(tiny.tapeType, TapeType.unknown);

    // Without a .p/.81 file name the same valid bytes stay unrecognized.
    var unhinted = await ZxTape.create(buildPFile(160));
    expect(unhinted.tapeType, TapeType.unknown);
  });

  test('zx81 .p: a valid TAP wrongly named .p is still detected as TAP',
      () async {
    var header = Uint8List(21);
    header[0] = 19; // block length, little-endian
    // flag 0x00, type 0x00, then 10-byte name + 3 words, checksum last
    var checksum = 0;
    for (var i = 2; i < 20; i++) {
      checksum ^= header[i];
    }
    header[20] = checksum;
    var tape = await ZxTape.create(header, fileName: 'game.p');
    expect(tape.tapeType, TapeType.tap);
  });

  test('zx81 .p: name encoding uppercases and maps unsupported characters',
      () async {
    var tape = await ZxTape.create(buildPFile(160),
        fileName: 'roms/Mazogs (1982)!.p');
    var result = await tape.toWavBytesWithBlocks(
      frequency: 44100,
      audioFilterType: AudioFilterType.none,
    );
    expect(result.blocks.first.title, 'MAZOGS (1982)?');
  });

  test('test block info from tap', () async {
    var input = await File('example/assets/roms/test.tap').readAsBytes();
    var tape = await ZxTape.create(input);
    var result = await tape.toWavBytesWithBlocks(
      frequency: 44100,
      audioFilterType: AudioFilterType.bassBoost,
    );
    print('Total blocks: ${result.blocks.length}');
    print('WAV bytes: ${result.wavBytes.length}');
    for (var b in result.blocks) {
      print('Block ${b.index}: type=${b.typeName}, title=${b.title}, '
          'sampleOffset=${b.sampleOffset}, timeOffset=${b.timeOffset}, '
          'duration=${b.duration}, dataLen=${b.dataLength}, isHeader=${b.isHeader}');
    }
    expect(result.blocks.isNotEmpty, true);
    // Verify offsets are monotonically increasing
    for (var i = 1; i < result.blocks.length; i++) {
      expect(result.blocks[i].sampleOffset >= result.blocks[i - 1].sampleOffset, true,
          reason: 'Block ${i} offset should be >= block ${i - 1} offset');
    }
    // Verify first block starts at 0
    expect(result.blocks.first.sampleOffset, 0);
    // Verify last block doesn't exceed WAV data (WAV has 44-byte header)
    var totalAudioSamples = ByteData.sublistView(result.wavBytes)
          .getUint32(40, Endian.little);
    expect(result.blocks.last.sampleOffset < totalAudioSamples, true,
        reason: 'Last block offset should be within WAV audio data');
  });

  test('generalized symbols apply start flags before their first pulse',
      () async {
    var tape = await ZxTape.create(_buildGeneralizedFlagTzx());
    var result = await tape.toWavBytesWithBlocks(
      frequency: 44100,
      audioFilterType: AudioFilterType.none,
    );

    // Metadata before the recording must not emit samples or shift it.
    expect(result.blocks.first.typeName, 'Unknown');
    expect(result.blocks[1].typeName, 'Data');
    expect(result.blocks[1].sampleOffset, 0);
    expect(result.blocks[1].timeOffset, Duration.zero);

    // Four one-pulse symbols use flags edge, unchanged, force-low and
    // force-high. The default edge is already included in the builder's next
    // pulse level; "unchanged" prolongs that first low pulse.
    var samples = result.wavBytes.sublist(44);
    expect(samples[20], 0);
    expect(samples[65], 0);
    expect(samples[109], 0);
    expect(samples[153], 255);
  });
}

Uint8List _buildGeneralizedFlagTzx() {
  var block = BytesBuilder();
  _addUint16(block, 0); // No tail pause in this block.
  _addUint32(block, 0); // No pilot/sync symbols.
  block.addByte(0); // Maximum pilot pulses (unused).
  block.addByte(0); // Pilot alphabet size (unused).
  _addUint32(block, 4); // Four data symbols.
  block.addByte(1); // One pulse per symbol.
  block.addByte(4); // Four symbols in the data alphabet.
  for (var flag = 0; flag < 4; flag++) {
    block.addByte(flag);
    _addUint16(block, 3500);
  }
  block.addByte(0x1b); // Symbol indexes 0, 1, 2, 3 (two bits each).

  var blockBytes = block.toBytes();
  var tzx = BytesBuilder()
    ..add('ZXTape!'.codeUnits)
    ..addByte(0x1a)
    ..add(<int>[1, 20])
    ..addByte(0x30)
    ..addByte(4)
    ..add('meta'.codeUnits)
    ..addByte(0x19);
  _addUint32(tzx, blockBytes.length);
  tzx.add(blockBytes);
  return tzx.toBytes();
}

void _addUint16(BytesBuilder target, int value) {
  var data = ByteData(2)..setUint16(0, value, Endian.little);
  target.add(data.buffer.asUint8List());
}

void _addUint32(BytesBuilder target, int value) {
  var data = ByteData(4)..setUint32(0, value, Endian.little);
  target.add(data.buffer.asUint8List());
}
