import 'dart:math';

import '../definitions.dart';
import 'binary_writer.dart';

/// Replaces each rectangular half-period coming from [WavBuilder] with a
/// half-sine arc of the same duration. Amplitude crosses zero at every pulse
/// boundary, so a run of equal-length pulses (e.g. the pilot tone) becomes a
/// mathematically clean sine — eliminating the odd-harmonic content of a
/// square wave.
class SineWriter extends BinaryWriter {
  bool _seriesVal = false;
  int _seriesLen = 0;

  SineWriter();

  @override
  void writeSample(int sample) {
    var bsv = sample == Definitions.signalValue;

    if (bsv == _seriesVal) {
      _seriesLen++;
      return;
    }

    _flush();

    _seriesVal = bsv;
    _seriesLen = 1;
  }

  void _flush() {
    if (_seriesLen <= 0) return;
    var sign = _seriesVal ? 1.0 : -1.0;
    // Midpoint sampling: treat each generated PCM sample as the center of its
    // sample interval. The half-sine therefore has its zero crossings at pulse
    // boundaries, i.e. between the last sample of one run and the first sample
    // of the next run. This avoids explicit zero-valued boundary samples and
    // gives a cleaner sign transition for zero-crossing / Schmitt-style
    // detectors.
    //
    // For a run of equal-length pulses this is still an exact discrete sine
    // wave, just shifted by half a sample. The peak lands exactly on a sample
    // for odd _seriesLen; for even _seriesLen it is split symmetrically across
    // the two center samples.
    for (var i = 0; i < _seriesLen; i++) {
      var s = sign * sin(pi * (i + 0.5) / _seriesLen);
      var v = (s * Definitions.signalValue).round();
      super.writeSample(v);
    }
    _seriesLen = 0;
  }

  @override
  void flush() {
    _flush();
    super.flush();
  }
}
