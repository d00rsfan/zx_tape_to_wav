import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zx_tape_to_wav_x/zx_tape_to_wav_x.dart';

List<int> word(int value) => [value & 255, (value >> 8) & 255];
List<int> triple(int value) => [...word(value), (value >> 16) & 255];
List<int> dword(int value) => [...triple(value), (value >> 24) & 255];
List<int> tone([int length = 3500, int count = 1]) => [
  0x12,
  ...word(length),
  ...word(count),
];
List<int> jump(int offset) => [0x23, ...word(offset)];
List<int> level(bool high) => [0x2b, ...dword(1), high ? 1 : 0];
List<int> extension(int id, List<int> payload) => [
  id,
  ...dword(payload.length),
  ...payload,
];
Uint8List tzx(List<List<int>> blocks, {int major = 1, int minor = 20}) =>
    Uint8List.fromList([
      ...'ZXTape!'.codeUnits,
      0x1a,
      major,
      minor,
      ...blocks.expand((block) => block),
    ]);

List<int> direct(
  List<int> data, {
  int used = 8,
  int ticks = 3500,
  int pause = 0,
}) => [
  0x15,
  ...word(ticks),
  ...word(pause),
  used,
  ...triple(data.length),
  ...data,
];

List<int> csw(
  List<int> rle, {
  int rate = 44100,
  int count = 3,
  int compression = 1,
  int pause = 0,
}) => extension(0x18, [
  ...word(pause),
  ...triple(rate),
  compression,
  ...dword(count),
  ...compression == 2 ? const ZLibEncoder().encodeBytes(rle) : rle,
]);

List<int> generalized({
  List<(int, List<int>)> pilot = const [],
  List<(int, int)> runs = const [],
  List<(int, List<int>)> symbols = const [],
  int count = 0,
  List<int> packed = const [],
}) => extension(0x19, [
  ...word(0),
  ...dword(runs.length),
  pilot.isEmpty ? 0 : pilot.first.$2.length,
  pilot.length & 255,
  ...dword(count),
  symbols.isEmpty ? 0 : symbols.first.$2.length,
  symbols.length & 255,
  for (final (flag, pulses) in pilot) ...[flag, ...pulses.expand(word)],
  for (final (symbol, repetitions) in runs) ...[symbol, ...word(repetitions)],
  for (final (flag, pulses) in symbols) ...[flag, ...pulses.expand(word)],
  ...packed,
]);

List<int> selection(List<(int, String)> choices) {
  final body = [
    choices.length,
    for (final (offset, title) in choices) ...[
      ...word(offset),
      title.length,
      ...title.codeUnits,
    ],
  ];
  return [0x28, ...word(body.length), ...body];
}

Future<TapeConversionResult> convert(
  List<List<int>> blocks, {
  int frequency = 48000,
  AudioFilterType filter = AudioFilterType.none,
  TzxPlaybackOptions options = const TzxPlaybackOptions(),
}) async => (await ZxTape.create(tzx(blocks))).toWavBytesWithBlocks(
  frequency: frequency,
  audioFilterType: filter,
  tzxOptions: options,
);

Uint8List samples(TapeConversionResult result) {
  final length = ByteData.sublistView(
    result.wavBytes,
  ).getUint32(40, Endian.little);
  return Uint8List.sublistView(result.wavBytes, 44, 44 + length);
}

int toneCount(TapeConversionResult result) =>
    result.blocks.where((block) => block.typeName == 'Tone').length;

void main() {
  test(
    '0x2A consumes all four bytes before the following audio block',
    () async {
      final result = await convert([
        [0x2a, ...dword(0)],
        tone(),
      ]);
      expect(result.blocks.map((b) => b.typeName), [
        'Stop (48K)',
        'Tone',
        'Pause',
      ]);
      expect(result.blocks[1].sampleOffset, 0);
      expect(result.blocks[1].duration, const Duration(milliseconds: 1));
      expect(result.warnings.single, contains('48K stop marker'));
    },
  );

  test('both public APIs default to 48000 Hz and allow 44100 Hz', () async {
    final tape = await ZxTape.create(tzx([tone(3500, 3)]));
    for (final wav in [
      await tape.toWavBytes(),
      (await tape.toWavBytesWithBlocks()).wavBytes,
    ]) {
      expect(ByteData.sublistView(wav).getUint32(24, Endian.little), 48000);
    }
    for (final rate in [44100, 48000]) {
      for (final filter in AudioFilterType.values) {
        final result = await tape.toWavBytesWithBlocks(
          frequency: rate,
          audioFilterType: filter,
        );
        final header = ByteData.sublistView(result.wavBytes);
        final length = header.getUint32(40, Endian.little);
        expect(header.getUint32(4, Endian.little), result.wavBytes.length - 8);
        expect(header.getUint16(20, Endian.little), 1);
        expect(header.getUint16(22, Endian.little), 1);
        expect(header.getUint32(24, Endian.little), rate);
        expect(header.getUint32(28, Endian.little), rate);
        expect(header.getUint16(32, Endian.little), 1);
        expect(header.getUint16(34, Endian.little), 8);
        expect(length, (rate * 2.003).ceil());
        expect(result.wavBytes.length, 44 + length + (length & 1));
        for (var i = 0; i < result.blocks.length; i++) {
          final block = result.blocks[i];
          final end = i + 1 < result.blocks.length
              ? result.blocks[i + 1].sampleOffset
              : length;
          expect(
            (block.duration.inMicroseconds * rate / 1000000).round() +
                block.sampleOffset,
            end,
          );
        }
      }
    }
    for (final rate in [0, 22050, 96000]) {
      await expectLater(tape.toWavBytes(frequency: rate), throwsArgumentError);
      await expectLater(
        tape.toWavBytesWithBlocks(frequency: rate),
        throwsArgumentError,
      );
    }
  });

  test('odd PCM length is padded without adding an audio sample', () async {
    final result = await convert([tone(73)]);
    expect(samples(result).length, 96002);
    final odd = await convert([tone(3500)], frequency: 44100);
    expect(samples(odd).length, 88245);
    expect(odd.wavBytes.length, 44 + 88245 + 1);
  });

  test('typed-data views are read within their supplied slice', () async {
    final input = tzx([tone()]);
    final backing = Uint8List.fromList([9, 9, ...input, 0, 0]);
    final tape = await ZxTape.create(
      Uint8List.sublistView(backing, 2, 2 + input.length),
    );
    expect(tape.tapeType, TapeType.tzx);
    expect(toneCount(await tape.toWavBytesWithBlocks()), 1);
    final truncated = Uint8List.sublistView(backing, 2, 2 + input.length - 1);
    await expectLater(
      (await ZxTape.create(truncated)).toWavBytes(),
      throwsFormatException,
    );
  });

  test(
    'small valid TAP data does not require an eight-byte detection probe',
    () async {
      final tape = await ZxTape.create(Uint8List.fromList([2, 0, 255, 255]));
      expect(tape.tapeType, TapeType.tap);
      expect((await tape.toWavBytesWithBlocks()).blocks.first.dataLength, 2);
    },
  );

  test(
    'a failed parse cannot later render its successfully parsed prefix',
    () async {
      final tape = await ZxTape.create(
        tzx([
          tone(),
          [0x00],
        ]),
      );
      for (var attempt = 0; attempt < 2; attempt++) {
        await expectLater(
          tape.toWavBytes(),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('block #1 at byte 15'),
            ),
          ),
        );
      }
    },
  );

  test('TZX major revision is validated, including short headers', () async {
    for (final bytes in [
      tzx([tone()], major: 2),
      Uint8List.fromList([..."ZXTape!".codeUnits, 0x1a]),
    ]) {
      await expectLater(
        (await ZxTape.create(bytes)).toWavBytes(),
        throwsFormatException,
      );
    }
    expect(
      toneCount(
        await (await ZxTape.create(
          tzx([tone()], minor: 99),
        )).toWavBytesWithBlocks(),
      ),
      1,
    );
  });

  test(
    'direct recording plays MSB-first levels and only the used last bits',
    () async {
      final result = await convert([
        direct([0xd0], used: 4),
        tone(),
      ]);
      final pcm = samples(result);
      expect(
        [pcm[24], pcm[72], pcm[120], pcm[168], pcm[216]],
        [255, 255, 0, 255, 255],
      );
      expect(result.blocks[1].sampleOffset, 192);
      expect(result.blocks.first.typeName, 'Direct Recording');
    },
  );

  for (final compression in [1, 2]) {
    for (final rate in [44100, 48000]) {
      test(
        'CSW compression $compression retains source timing at $rate Hz',
        () async {
          final result = await convert([
            level(true),
            csw([44, 44, 0, ...dword(300)], compression: compression),
            tone(),
          ], frequency: rate);
          final pcm = samples(result);
          final end = (388 * rate / 44100).ceil();
          expect(result.blocks[2].sampleOffset, end);
          expect(pcm[(20 * rate / 44100).round()], 255);
          expect(pcm[(65 * rate / 44100).round()], 0);
          expect(pcm[(100 * rate / 44100).round()], 255);
          expect(
            pcm[end + 10],
            255,
            reason: 'CSW leaves the last played level',
          );
        },
      );
    }
  }

  test(
    'CSW resampling does not round every short pulse independently',
    () async {
      for (final rate in [44100, 48000]) {
        final result = await convert([
          csw(List.filled(44100, 1), count: 44100),
          tone(),
        ], frequency: rate);
        expect(result.blocks[1].sampleOffset, rate);
      }
    },
  );

  test('set-signal-level blocks change phase without adding time', () async {
    final result = await convert([level(true), tone(), level(false), tone()]);
    expect(samples(result)[24], 255);
    expect(samples(result)[72], 0);
    expect(result.blocks[2].sampleOffset, 48);
    expect(result.blocks[2].duration, Duration.zero);
  });

  test('nonzero pauses finish the pulse for 1 ms then hold low', () async {
    final result = await convert([
      level(true),
      [0x20, ...word(5)],
      tone(),
    ]);
    expect(samples(result)[24], 255);
    expect(samples(result)[72], 0);
    expect(result.blocks[2].sampleOffset, 240);
    expect(samples(result)[264], 0);
  });

  test(
    'zero pauses and conditional stops have explicit WAV policies',
    () async {
      final zero = [0x20, ...word(0)];
      final continued = await convert([level(true), zero, tone()]);
      expect(samples(continued)[24], 255);
      expect(continued.warnings.single, contains('continuing'));
      expect(
        toneCount(
          await convert([
            zero,
            tone(),
          ], options: const TzxPlaybackOptions(stopAtStopBlock: true)),
        ),
        0,
      );
      for (final is48K in [false, true]) {
        final result = await convert([
          [0x2a, ...dword(0)],
          tone(),
        ], options: TzxPlaybackOptions(stopAtStopBlock: true, is48K: is48K));
        expect(toneCount(result), is48K ? 0 : 1);
      }
    },
  );

  test(
    'jump offsets are relative to the current block and include metadata',
    () async {
      expect(toneCount(await convert([jump(1), tone()])), 1);
      expect(toneCount(await convert([jump(2), tone(), tone()])), 1);
      final result = await convert([
        jump(2),
        [0x30, 1, 65],
        tone(),
      ]);
      expect(result.blocks.first.typeName, 'Tone');
    },
  );

  test('signed backward jumps can reach an unplayed sequence', () async {
    final result = await convert([
      jump(3),
      tone(),
      jump(3),
      jump(-2),
      tone(),
      tone(7000),
    ]);
    expect(toneCount(result), 2);
    expect(result.blocks[0].duration, const Duration(milliseconds: 1));
    expect(result.blocks[1].duration, const Duration(milliseconds: 2));
  });

  test('loops render the exact count and allow nested sequences', () async {
    final result = await convert([
      [0x24, ...word(3)],
      [0x24, ...word(2)],
      tone(),
      [0x25],
      [0x25],
    ]);
    expect(toneCount(result), 6);
  });

  test(
    'call sequences return through every relative target in order',
    () async {
      final result = await convert([
        [0x26, ...word(2), ...word(2), ...word(4)],
        jump(5),
        tone(),
        [0x27],
        tone(7000),
        [0x27],
      ]);
      expect(toneCount(result), 2);
      expect(result.blocks[0].duration, const Duration(milliseconds: 1));
      expect(result.blocks[1].duration, const Duration(milliseconds: 2));
    },
  );

  test('calls work with backward targets and within loops', () async {
    final result = await convert([
      jump(3),
      tone(),
      [0x27],
      [0x24, ...word(3)],
      [0x26, ...word(1), ...word(-3)],
      [0x25],
    ]);
    expect(toneCount(result), 3);
  });

  test(
    'loops inside a called sequence return after their last iteration',
    () async {
      final result = await convert([
        [0x26, ...word(1), ...word(2)],
        jump(5),
        [0x24, ...word(3)],
        tone(),
        [0x25],
        [0x27],
      ]);
      expect(toneCount(result), 3);
    },
  );

  test(
    'selection uses the first option or the caller-selected option',
    () async {
      final blocks = [
        selection([(1, 'First'), (3, 'Second')]),
        tone(),
        jump(2),
        tone(7000),
      ];
      final first = await convert(blocks);
      expect(toneCount(first), 1);
      expect(first.warnings.single, contains('First'));
      final second = await convert(
        blocks,
        options: TzxPlaybackOptions(
          selectBlock: (index, choices) {
            expect(index, 0);
            expect(choices.map((c) => c.description), ['First', 'Second']);
            return 1;
          },
        ),
      );
      expect(second.blocks.first.duration, const Duration(milliseconds: 2));
      expect(second.warnings, isEmpty);
    },
  );

  test('selection offsets are signed', () async {
    final result = await convert([
      jump(3),
      tone(),
      jump(2),
      selection([(-2, 'Back')]),
    ]);
    expect(toneCount(result), 1);
  });

  test('malformed and cyclic control flow fails with a useful error', () async {
    final invalid = <List<List<int>>>[
      [jump(0)],
      [jump(-1)],
      [jump(2)],
      [jump(1), jump(-1)],
      [
        [0x25],
      ],
      [
        [0x24, ...word(0)],
      ],
      [
        [0x24, ...word(2)],
        tone(),
      ],
      [
        [0x27],
      ],
      [
        [0x26, ...word(1), ...word(1)],
        tone(),
      ],
      [
        [0x26, ...word(1), ...word(0)],
      ],
      [selection([])],
    ];
    for (final blocks in invalid) {
      await expectLater(
        convert(blocks, options: const TzxPlaybackOptions(maxBlockVisits: 20)),
        throwsFormatException,
        reason: '$blocks',
      );
    }
    await expectLater(
      convert([
        selection([(1, 'A')]),
        tone(),
      ], options: TzxPlaybackOptions(selectBlock: (_, _) => -1)),
      throwsArgumentError,
    );
  });

  test(
    'metadata, deprecated metadata and extensions preserve block alignment',
    () async {
      final metadata = [
        [0x21, 1, 65],
        [0x22],
        [0x30, 1, 65],
        [0x31, 1, 1, 65],
        [0x32, ...word(4), 1, 0, 1, 65],
        [0x33, 1, 0, 0, 0],
        [0x34, ...List.filled(8, 0)],
        [0x35, ...List.filled(16, 65), ...dword(3), 0, 0, 0],
        [0x40, 0, ...triple(3), 0, 0, 0],
        [0x5a, ...'XTape!'.codeUnits, 0x1a, 1, 20],
        extension(0x60, [0, 0, 0]),
      ];
      final result = await convert([...metadata, tone()]);
      expect(toneCount(result), 1);
      expect(
        result.blocks.firstWhere((b) => b.typeName == 'Tone').sampleOffset,
        0,
      );
      expect(result.warnings.length, 3);
    },
  );

  test('generalized pilot repetitions produce alternating pulses', () async {
    final encoded = generalized(
      pilot: [
        (0, [3500, 0]),
      ],
      runs: [(0, 4)],
    );
    final result = await convert([encoded]);
    final reference = await convert([tone(3500, 4)]);
    expect(samples(result), samples(reference));
  });

  test('generalized same-level flags prolong the previous pulse', () async {
    final result = await convert([
      generalized(
        symbols: [
          (3, [3500]),
          (1, [3500]),
          (0, [3500]),
          (2, [3500]),
        ],
        count: 4,
        packed: [0x1b],
      ),
    ]);
    final pcm = samples(result);
    expect([pcm[24], pcm[72], pcm[120], pcm[168]], [255, 255, 0, 0]);
  });

  test(
    'generalized alphabets handle one symbol, 256 symbols and cross-byte indexes',
    () async {
      final one = await convert([
        generalized(
          symbols: [
            (0, [3500]),
          ],
          count: 3,
        ),
      ]);
      expect(one.blocks.first.duration, const Duration(milliseconds: 3));
      final all = await convert([
        generalized(
          symbols: List.generate(256, (i) => (i.isEven ? 2 : 3, [3500])),
          count: 2,
          packed: [0, 255],
        ),
      ]);
      expect([samples(all)[24], samples(all)[72]], [0, 255]);
      final cross = await convert([
        generalized(
          symbols: [
            (2, [3500]),
            (3, [3500]),
            (2, [7000]),
          ],
          count: 5,
          packed: [0x18, 0x40],
        ),
      ]);
      expect(cross.blocks.first.duration, const Duration(milliseconds: 6));
    },
  );

  test(
    'generalized expansion and very long pulses obey conversion limits',
    () async {
      final huge = generalized(
        symbols: [
          (0, [0]),
        ],
        count: 0xffffffff,
      );
      await expectLater(
        convert([
          huge,
        ], options: const TzxPlaybackOptions(maxSignalOperations: 10)),
        throwsFormatException,
      );
      await expectLater(
        convert(
          [
            csw([0, ...dword(0xffffffff)], count: 1),
          ],
          options: const TzxPlaybackOptions(maxDuration: Duration(seconds: 5)),
        ),
        throwsFormatException,
      );
    },
  );

  test(
    'progress remains monotonic through loops and finishes at 100',
    () async {
      final progress = <int>[];
      final tape = await ZxTape.create(
        tzx([
          [0x24, ...word(3)],
          tone(),
          [0x25],
        ]),
      );
      await tape.toWavBytes(progress: progress.add);
      expect(progress.last, 100);
      expect(progress, orderedEquals([...progress]..sort()));
    },
  );

  test('known block payloads reject every truncated prefix', () async {
    final blocks = [
      [0x10, ...word(0), ...word(2), 255, 255],
      [0x11, ...List.filled(12, 0), 8, ...word(0), ...triple(1), 255],
      tone(),
      [0x13, 1, ...word(3500)],
      [0x14, ...word(3500), ...word(7000), 8, ...word(0), ...triple(1), 255],
      direct([255]),
      csw([44, 44, 44]),
      csw([44, 44, 44], compression: 2),
      generalized(
        symbols: [
          (0, [3500]),
        ],
        count: 3,
      ),
      [0x20, ...word(1)],
      [0x21, 2, 65, 65],
      jump(1),
      [0x24, ...word(2)],
      [0x26, ...word(1), ...word(1)],
      selection([(1, 'Next')]),
      [0x2a, ...dword(0)],
      level(true),
      [0x30, 2, 65, 65],
      [0x31, 1, 2, 65, 65],
      [0x32, ...word(1), 0],
      [0x33, 1, 0, 0, 0],
      [0x34, ...List.filled(8, 0)],
      [0x35, ...List.filled(16, 0), ...dword(1), 0],
      [0x40, 0, ...triple(1), 0],
      [0x5a, ...'XTape!'.codeUnits, 0x1a, 1, 20],
      extension(0x60, [0, 0]),
    ];
    for (final block in blocks) {
      for (var end = 1; end < block.length; end++) {
        await expectLater(
          convert([block.sublist(0, end)]),
          throwsFormatException,
          reason:
              'ID ${block.first.toRadixString(16)} prefix $end/${block.length}',
        );
      }
    }
  });

  test(
    'invalid declared lengths, symbols and CSW encodings are rejected',
    () async {
      final badZlib = csw([44, 44, 44], compression: 2);
      badZlib[badZlib.length - 1] ^= 255;
      for (final block in [
        [0x2a, ...dword(1)],
        extension(0x2b, [1, 0]),
        level(true)..[5] = 2,
        direct([255], used: 0),
        direct([255], used: 9),
        direct([255], ticks: 0),
        csw([1], count: 2),
        csw([1, 1], count: 1),
        csw([1], count: 1, rate: 0),
        csw([0], count: 1),
        csw([0, ...dword(0)], count: 1),
        csw([1], count: 1, compression: 3),
        badZlib,
        csw(List.filled(10000, 1), count: 1, compression: 2),
        generalized(
          symbols: [
            (0, [3500]),
            (1, [3500]),
            (2, [3500]),
          ],
          count: 1,
          packed: [0xc0],
        ),
        generalized(
          pilot: [
            (0, [3500]),
          ],
          runs: [(1, 1)],
        ),
        generalized(
          symbols: [
            (4, [3500]),
          ],
          count: 1,
        ),
        extension(0x19, [...List.filled(14, 0), 0]),
      ]) {
        await expectLater(
          convert([block, tone()]),
          throwsFormatException,
          reason: 'ID ${block.first.toRadixString(16)}',
        );
      }
    },
  );
}
