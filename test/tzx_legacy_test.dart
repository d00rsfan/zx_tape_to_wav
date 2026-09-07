import 'package:flutter_test/flutter_test.dart';

import 'tzx_compatibility_test.dart'
    show convert, dword, word, triple, tone, samples, generalized;

List<int> rom({bool msbFirst = true, int checksum = 1, int usedBits = 2}) {
  final payload = [
    ...[3500, 2, 7000, 0, 3500, 7000, 7000, 3500].expand(word),
    checksum,
    ...[10500, 3500, 14000, 3500, 3500, 1].expand(word),
    usedBits,
    msbFirst ? 1 : 0,
    ...word(0),
    ...triple(2),
    0x80,
    0x80,
  ];
  return [0x16, ...dword(payload.length + 4), ...payload];
}

List<int> turbo({bool msbFirst = false, int extraBits = 9}) {
  final payload = [
    ...word(3500),
    ...word(7000),
    extraBits,
    ...word(1),
    0x01,
    2,
    msbFirst ? 1 : 0,
    ...word(1),
    0x02,
    ...word(0),
    ...triple(1),
    0x80,
  ];
  return [0x17, ...dword(payload.length + 4), ...payload];
}

List<int> waveSequence(List<int> waves) => [
  0x13,
  waves.length * 2,
  for (final wave in waves) ...[...word(wave), ...word(wave)],
];

void main() {
  test(
    'legacy C64 ROM plays pilot, sync, bit order, XOR and finish waves',
    () async {
      for (final msb in [true, false]) {
        final result = await convert([rom(msbFirst: msb), tone()]);
        final bits = msb ? [1, 0, 0, 0, 0, 0, 0, 0] : [0, 0, 0, 0, 0, 0, 0, 1];
        final last = msb ? [1, 0] : [0, 1];
        final waves = [
          3500,
          3500,
          7000,
          for (final bit in [...bits, 0])
            ...bit == 0 ? [3500, 7000] : [7000, 3500],
          10500,
          3500,
          for (final bit in [...last, 0])
            ...bit == 0 ? [3500, 7000] : [7000, 3500],
          14000,
          3500,
          3500,
        ];
        final reference = await convert([waveSequence(waves), tone()]);
        expect(samples(result), samples(reference));
        expect(result.blocks.first.typeName, 'C64 ROM Data');
        expect(result.blocks.first.dataLength, 2);
      }
    },
  );

  test(
    'legacy C64 ROM supports disabled and zero-initialized parity',
    () async {
      final disabled = await convert([rom(checksum: 255)]);
      final zero = await convert([rom(checksum: 0)]);
      // Two additional parity bits, each made of two waves with 3500+7000 T
      // pulse lengths: 12 ms more audio overall.
      expect(samples(zero).length - samples(disabled).length, 576);
    },
  );

  test(
    'legacy C64 turbo handles lead/trailer bytes and extra-bit placement',
    () async {
      for (final msb in [false, true]) {
        for (final after in [false, true]) {
          final result = await convert([
            turbo(msbFirst: msb, extraBits: after ? 13 : 9),
            tone(),
          ]);
          final lead = msb
              ? [0, 0, 0, 0, 0, 0, 0, 1]
              : [1, 0, 0, 0, 0, 0, 0, 0];
          final data = msb ? [1, 0] : [0, 1];
          final trail = msb
              ? [0, 0, 0, 0, 0, 0, 1, 0]
              : [0, 1, 0, 0, 0, 0, 0, 0];
          final bits = [
            for (final byte in [lead, data, trail]) ...[
              if (!after) 1,
              ...byte,
              if (after) 1,
            ],
          ];
          final reference = await convert([
            waveSequence(bits.map((b) => b == 0 ? 3500 : 7000).toList()),
            tone(),
          ]);
          expect(samples(result), samples(reference));
          expect(result.blocks.first.typeName, 'C64 Turbo Data');
        }
      }
    },
  );

  test('legacy C64 lengths are bounded and truncated payloads fail', () async {
    for (final block in [rom(), turbo()]) {
      for (var end = 1; end < block.length; end++) {
        await expectLater(
          convert([block.sublist(0, end)]),
          throwsFormatException,
        );
      }
      final shortLength = [...block];
      shortLength[1]--;
      await expectLater(convert([shortLength, tone()]), throwsFormatException);
    }
    await expectLater(convert([rom(checksum: 2)]), throwsFormatException);
    await expectLater(convert([rom(usedBits: 9)]), throwsFormatException);
    await expectLater(convert([turbo(extraBits: 16)]), throwsFormatException);
  });

  test(
    'generalized ROM encoding matches a standard-speed block sample for sample',
    () async {
      final standard = [0x10, ...word(0), ...word(2), 0, 0];
      final encoded = generalized(
        pilot: [
          (0, [2168, 0]),
          (0, [667, 735]),
        ],
        runs: [(0, 8063), (1, 1)],
        symbols: [
          (0, [855, 855]),
          (0, [1710, 1710]),
        ],
        count: 16,
        packed: [0, 0],
      );
      for (final rate in [44100, 48000]) {
        expect(
          samples(await convert([encoded], frequency: rate)),
          samples(await convert([standard], frequency: rate)),
        );
      }
    },
  );
}
