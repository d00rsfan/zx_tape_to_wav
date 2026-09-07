import 'dart:io';

import 'package:zx_tape_to_wav_x/zx_tape_to_wav_x.dart';

void main() async {
  await new File('assets/roms/test.tzx').readAsBytes().then((input) =>
      ZxTape.create(input)
          .then((tape) => tape.toWavBytes(
              frequency: 44100,
              progress: (percents) {
                print('progress => $percents');
              }))
          .then(
              (output) => new File('assets/out/tzx.wav').writeAsBytes(output)));
}
