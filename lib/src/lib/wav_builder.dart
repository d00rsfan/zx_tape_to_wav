import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ReadBuffer;

import 'blocks.dart';
import 'definitions.dart';
import 'enums.dart';
import 'extensions.dart';
import 'tape_block_info.dart';
import 'tzx_playback_options.dart';
import 'writers/bass_boost_writer.dart';
import 'writers/binary_writer.dart';
import 'writers/meander_writer.dart';
import 'writers/sine_writer.dart';
import 'writers/tapir_writer.dart';

class WavBuilder {
  double _cpuTimeStamp = 0;
  double _cpuTimeBase = 0;
  double _sndTimeBase = 0;
  bool _currentLevel = false;
  int _samplesWritten = 0;
  final int _cpuFreq = 3500000;
  final List<BlockBase> blocks;
  final int frequency;
  final int bits = 8;
  final int channels = 1;
  final int audioFormat = 1; //pcm
  final Function(int percents)? progress;
  final TzxPlaybackOptions tzxOptions;
  final bool appendTrailingPause;
  int _signalOperations = 0;
  int _activeBlockIndex = 0;
  late final int _maxSamples;
  late BinaryWriter _writer;
  final List<TapeBlockInfo> _blockInfos = [];
  final List<String> _warnings = [];

  List<TapeBlockInfo> get blockInfos => _blockInfos;
  List<String> get warnings => _warnings;

  WavBuilder(
    this.blocks,
    this.frequency,
    this.progress, {
    AudioFilterType audioFilterType = AudioFilterType.heuristic,
    this.tzxOptions = const TzxPlaybackOptions(),
    this.appendTrailingPause = false,
  }) {
    if (frequency != 44100 && frequency != 48000) {
      throw ArgumentError.value(
        frequency,
        'frequency',
        'Expected 44100 or 48000 Hz',
      );
    }
    if (tzxOptions.maxBlockVisits <= 0 ||
        tzxOptions.maxSignalOperations <= 0 ||
        tzxOptions.maxDuration <= Duration.zero) {
      throw ArgumentError('TZX conversion limits must be positive');
    }
    _maxSamples = tzxOptions.maxDuration.inMicroseconds * frequency ~/ 1000000;
    _writer = _determineWriter(audioFilterType);
    var timeBase = _getLCM(frequency, _cpuFreq);
    _cpuTimeBase = timeBase / _cpuFreq;
    _sndTimeBase = timeBase / frequency;
  }

  BinaryWriter _determineWriter(AudioFilterType filterType) {
    switch (filterType) {
      case AudioFilterType.none:
        return MeanderWriter();
      case AudioFilterType.bassBoost:
        return BassBoostWriter(frequency);
      case AudioFilterType.tapir:
        return TapirWriter(frequency);
      case AudioFilterType.sine:
        return SineWriter();
      case AudioFilterType.heuristic:
        if (blocks.any((element) => element is GeneralizedDataBlock)) {
          return _determineWriter(AudioFilterType.tapir);
        }
        return _determineWriter(AudioFilterType.bassBoost);
    }
  }

  Uint8List toBytes() {
    final loops = <_LoopFrame>[];
    final calls = <_CallFrame>[];
    String? currentGroupName;
    var visits = 0;
    var lastProgress = -1;
    var stopped = false;
    var i = 0;
    while (i < blocks.length) {
      _activeBlockIndex = i;
      if (++visits > tzxOptions.maxBlockVisits) {
        throw FormatException(
          'TZX block visit limit exceeded at block #$i (possible control-flow cycle)',
        );
      }
      final percent = i * 99 ~/ blocks.length;
      if (percent > lastProgress) {
        progress?.call(percent);
        lastProgress = percent;
      }
      var block = blocks[i];
      var next = i + 1;
      if (block is LoopStartBlock) {
        loops.add(_LoopFrame(i, block.repetitions));
      } else if (block is LoopEndBlock) {
        if (loops.isEmpty) {
          throw FormatException('Loop end without loop start at block #$i');
        }
        final frame = loops.last;
        if (--frame.remaining > 0) {
          next = frame.index + 1;
        } else {
          loops.removeLast();
        }
      } else if (block is JumpToBlock) {
        next = _target(i, block.offset);
      } else if (block is CallSequenceBlock) {
        if (block.offsets.isNotEmpty) {
          calls.add(_CallFrame(i, block.offsets, loops.length));
          next = _target(i, block.offsets.first, allowEnd: false);
        }
      } else if (block is ReturnFromSequenceBlock) {
        if (calls.isEmpty) {
          throw FormatException('Return without call at block #$i');
        }
        final frame = calls.last;
        if (loops.length != frame.loopDepth) {
          throw FormatException('Return with an unfinished loop at block #$i');
        }
        if (frame.nextCall < frame.offsets.length) {
          next = _target(
            frame.index,
            frame.offsets[frame.nextCall++],
            allowEnd: false,
          );
        } else {
          next = frame.index + 1;
          calls.removeLast();
        }
      } else if (block is SelectBlock) {
        final choices = List<SelectInfo>.unmodifiable(block.selectInfo);
        if (choices.isEmpty) {
          throw FormatException('Empty selection menu at block #$i');
        }
        final selected = tzxOptions.selectBlock?.call(i, choices) ?? 0;
        if (selected < 0 || selected >= choices.length) {
          throw ArgumentError.value(
            selected,
            'selection',
            'Invalid choice for block #$i',
          );
        }
        if (tzxOptions.selectBlock == null) {
          _warnings.add(
            'Selection at block #$i: using first choice "${choices.first.description}"',
          );
        }
        next = _target(i, choices[selected].offset);
      } else if (block is GroupStartBlock) {
        currentGroupName = block.groupName;
      } else if (block is GroupEndBlock) {
        currentGroupName = null;
      } else {
        final stop =
            block is PauseOrStopTheTapeBlock && block.duration == 0 ||
            block is StopIf48KBlock && tzxOptions.is48K;
        _renderBlock(block, currentGroupName);
        if (stop) {
          if (tzxOptions.stopAtStopBlock) {
            stopped = true;
            break;
          }
          _warnings.add('Stop marker at block #$i: continuing WAV conversion');
        } else if (block is StopIf48KBlock) {
          _warnings.add(
            '48K stop marker at block #$i: ignored for a non-48K target',
          );
        }
      }
      i = next;
    }
    if (!stopped && (loops.isNotEmpty || calls.isNotEmpty)) {
      throw FormatException(
        'Tape ended with an unfinished loop or call sequence',
      );
    }
    if (appendTrailingPause) {
      _renderBlock(
        PauseOrStopTheTapeBlock(
          blocks.length,
          ReadBuffer(ByteData(0)),
          duration: 2000,
        ),
        null,
      );
    }
    _writer.flush();
    final wav = _fillHeader(
      _writer.bytes,
      frequency,
      bits,
      channels,
      audioFormat,
    );
    progress?.call(100);
    return wav;
  }

  int _target(int index, int offset, {bool allowEnd = true}) {
    final target = index + offset;
    if (target < 0 ||
        target > blocks.length ||
        !allowEnd && target == blocks.length) {
      throw FormatException(
        'Target block #$target from block #$index is outside the tape',
      );
    }
    if (target == index) {
      throw FormatException('Self-jump at block #$index would loop forever');
    }
    return target;
  }

  void _renderBlock(BlockBase block, String? groupName) {
    final start = _samplesWritten;
    _addBlockSoundData(block);
    _blockInfos.add(
      TapeBlockInfo.fromBlock(
        block,
        _blockInfos.length,
        start,
        _samplesWritten,
        frequency,
        groupName: groupName,
      ),
    );
  }

  void _checkSignalWork() {
    if (++_signalOperations > tzxOptions.maxSignalOperations) {
      throw FormatException(
        'Signal operation limit exceeded at block #$_activeBlockIndex',
      );
    }
  }

  void _addBlockSoundData(BlockBase? block) {
    if (block is DataBlock) {
      if (block is! PureDataBlock) {
        for (var i = 0; i < block.pilotLen; i++) {
          _addEdge(block.pilotPulseLen);
        }
        _addEdge(block.firstSyncLen);
        _addEdge(block.secondSyncLen);
      }

      if (block.data.isEmpty) {
        _warnings.add('Block #${block.index} has empty data');
      }
      if (block.data.isNotEmpty) {
        for (var i = 0; i < block.data.length - 1; i++) {
          var d = block.data[i];
          for (var j = 7; j >= 0; j--) {
            var bit = d & (1 << j) != 0;

            if (bit) {
              _addEdge(block.oneLen);
              _addEdge(block.oneLen);
            } else {
              _addEdge(block.zeroLen);
              _addEdge(block.zeroLen);
            }
          }
        }

        // Last byte
        var d = block.data[block.data.length - 1];

        for (var i = 7; i >= (8 - block.rem); i--) {
          var bit = d & (1 << i) != 0;

          if (bit) {
            _addEdge(block.oneLen);
            _addEdge(block.oneLen);
          } else {
            _addEdge(block.zeroLen);
            _addEdge(block.zeroLen);
          }
        }
      }
      if (block.tailMs > 0) {
        _addPause(block.tailMs);
      }
    } else if (block is Zx81DataBlock) {
      _addPause(Zx81DataBlock.leadInMs);
      block.name.forEach(_addZx81Byte);
      block.data.forEach(_addZx81Byte);
    } else if (block is PureToneBlock) {
      for (var i = 0; i < block.pulses; i++) {
        _addEdge(block.pulseLen);
      }
    } else if (block is PulseSequenceBlock) {
      block.pulses.forEach((pulse) {
        _addEdge(pulse);
      });
    } else if (block is PauseOrStopTheTapeBlock) {
      _addPause(block.duration);
    } else if (block is GeneralizedDataBlock) {
      block.data.forEach((item) {
        _checkSignalWork();
        _startGeneralizedSymbol(item.t);
        for (var i = 0; i < item.d.length; i++) {
          var s = item.d[i];
          if (s == 0) break;
          _addEdge(s);
        }
      });
      if (block.tailMs > 0) _addPause(block.tailMs);
    } else if (block is DirectRecordingBlock) {
      for (var i = 0; i < block.data.length; i++) {
        final used = i == block.data.length - 1 ? block.usedBits : 8;
        for (var bit = 7; bit >= 8 - used; bit--) {
          _currentLevel = block.data[i] & (1 << bit) != 0;
          _appendLevelBool(block.tStatesPerSample, _currentLevel);
        }
      }
      _addPause(block.tailMs);
    } else if (block is C64RomBlock) {
      for (var i = 0; i < block.pilotWaves; i++) {
        _c64Wave(block.pilotLength);
      }
      _c64Wave(block.sync1);
      _c64Wave(block.sync2);
      void bit(int value) {
        _c64Wave(value == 0 ? block.zero1 : block.one1);
        _c64Wave(value == 0 ? block.zero2 : block.one2);
      }

      for (var i = 0; i < block.data.length; i++) {
        final last = i == block.data.length - 1;
        var checksum = block.checksum;
        for (final value in c64Bits(
          block.data[i],
          last ? block.usedBits : 8,
          block.msbFirst,
        )) {
          bit(value);
          checksum ^= value;
        }
        if (block.checksum != 255) bit(checksum);
        _c64Wave(last ? block.finishData1 : block.finishByte1);
        _c64Wave(last ? block.finishData2 : block.finishByte2);
      }
      for (var i = 0; i < block.trailingWaves; i++) {
        _c64Wave(block.trailingLength);
      }
      _addPause(block.tailMs);
    } else if (block is C64TurboBlock) {
      void extra() {
        for (var i = 0; i < (block.extraBits & 3); i++) {
          _c64Wave(block.extraBits & 8 == 0 ? block.zero : block.one);
        }
      }

      void byte(int value, int count) {
        if (block.extraBits & 4 == 0) extra();
        for (final bit in c64Bits(value, count, block.msbFirst)) {
          _c64Wave(bit == 0 ? block.zero : block.one);
        }
        if (block.extraBits & 4 != 0) extra();
      }

      for (var i = 0; i < block.leadBytes; i++) {
        byte(block.leadByte, 8);
      }
      for (var i = 0; i < block.data.length; i++) {
        byte(block.data[i], i == block.data.length - 1 ? block.usedBits : 8);
      }
      for (var i = 0; i < block.trailingBytes; i++) {
        byte(block.trailingByte, 8);
      }
      _addPause(block.tailMs);
    } else if (block is CswRecordingBlock) {
      final startTime = _cpuTimeStamp;
      final sourceTimeBase = _cpuFreq * _cpuTimeBase / block.sampleRate;
      var sourceSamples = 0;
      var pulseIndex = 0;
      for (final length in block.pulses) {
        _checkSignalWork();
        if (pulseIndex++ > 0) _currentLevel = !_currentLevel;
        sourceSamples += length;
        // Resample cumulative source time; rounding each pulse loses timing.
        _cpuTimeStamp = startTime + sourceSamples * sourceTimeBase;
        _emitSamples(
          _currentLevel ? Definitions.signalValue : -Definitions.signalValue,
        );
      }
      // Unlike encoded pulse blocks, CSW retains the last emitted level.
      _addPause(block.tailMs);
    } else if (block is SetSignalLevelBlock) {
      _currentLevel = block.high;
    } else if (block is SnapshotBlock) {
      _warnings.add(
        'Embedded snapshot at block #${block.index} is emulator state and has no tape audio',
      );
    } else if (block is EmulationInfoBlock) {
      _warnings.add(
        'Deprecated emulation settings at block #${block.index} have no tape audio',
      );
    } else if (block is ExtensionBlock) {
      _warnings.add(
        'Skipped unknown extension 0x${block.id.toRadixString(16)} at block #${block.index}; its contents cannot be rendered',
      );
    }
  }

  // A ZX81 byte is sent MSB first, each bit as a burst of pulses (4 for "0",
  // 9 for "1") closed by a silence gap. Pulses are emitted low half first,
  // so the level is always back at low when the gap starts and the gap
  // simply extends the final low half-period (520 + 4169 = 4689 T of low
  // between the last pulse of one bit and the first pulse of the next).
  void _addZx81Byte(int value) {
    for (var i = 7; i >= 0; i--) {
      var pulses = value & (1 << i) != 0
          ? Zx81DataBlock.onePulses
          : Zx81DataBlock.zeroPulses;
      for (var j = 0; j < pulses; j++) {
        _addEdge(Zx81DataBlock.pulseLowLen);
        _addEdge(Zx81DataBlock.pulseHighLen);
      }
      _continuePrevious(Zx81DataBlock.bitGapLen);
    }
  }

  void _c64Wave(int length) {
    _checkSignalWork();
    if (length == 0) return;
    _currentLevel = false;
    _addEdge(length);
    _addEdge(length);
  }

  // _currentLevel already holds the NEXT pulse level after _addEdge. The
  // default edge is therefore already accounted for. "Same level" cancels
  // that edge; applying another toggle for flag 0 would flatten a pilot made
  // of repeated one-pulse symbols.
  void _startGeneralizedSymbol(int flag) {
    switch (flag) {
      case 0:
        break;
      case 1:
        _currentLevel = !_currentLevel;
        break;
      case 2:
        _currentLevel = false;
        break;
      case 3:
        _currentLevel = true;
        break;
      default:
        throw ArgumentError('Invalid generalized symbol flag $flag');
    }
  }

  void _appendLevel(int len, int lvl) {
    _checkSignalWork();
    _cpuTimeStamp += len * _cpuTimeBase;
    _emitSamples(lvl);
  }

  void _emitSamples(int lvl) {
    // A tiny tolerance avoids a phantom sample at exact rational boundaries.
    final endSample = (_cpuTimeStamp / _sndTimeBase - 1e-7).ceil();
    if (endSample > _maxSamples) {
      throw FormatException(
        'WAV duration limit exceeded at block #$_activeBlockIndex',
      );
    }
    while (_samplesWritten < endSample) {
      _writer.writeSample(lvl);
      _samplesWritten++;
    }
  }

  void _appendLevelBool(int len, bool level) {
    var lvl = -Definitions.signalValue;

    if (level) {
      lvl = -lvl;
    }
    _appendLevel(len, lvl);
  }

  void _addEdge(int len) {
    if (len == 0) {
      _checkSignalWork();
      return;
    }
    _appendLevelBool(len, _currentLevel);
    _currentLevel = !_currentLevel;
  }

  void _continuePrevious(int len) {
    _appendLevelBool(len, _currentLevel);
  }

  void _addPause(int lenMs) {
    if (lenMs == 0) return;

    // Finish the preceding pulse for 1 ms, then hold the low level for the
    // remainder. A zero pause must leave the current level untouched.
    _appendLevelBool(_cpuFreq ~/ 1000, _currentLevel);
    _currentLevel = false;
    if (lenMs > 1) _appendLevelBool((lenMs - 1) * (_cpuFreq ~/ 1000), false);
  }

  Uint8List _fillHeader(
    List<int> bytes,
    int frequency,
    int bitsPerSample,
    int channels,
    int audioFormat,
  ) {
    final List<int> header = [];
    final utf8encoder = new Utf8Encoder();

    //   char riff[4];  // should be "RIFF"
    header.addAll(utf8encoder.convert('RIFF'));
    //   uint32_t len8; // file length - 8
    final padding = bytes.length.isOdd ? 1 : 0;
    header.addAll((36 + bytes.length + padding).asByteList(4));
    //   char wave[4];  // should be "WAVE"
    header.addAll(utf8encoder.convert('WAVE'));
    //   char fmt[4];   // should be "fmt "
    header.addAll(utf8encoder.convert('fmt '));
    //   uint32_t fdatalen; // should be 16 (0x10)
    header.addAll(16.asByteList(4));
    //   uint16_t ftag;     // format tag, 1 = pcm
    header.addAll(audioFormat.asByteList(2));
    //   uint16_t channels; // 2 for stereo
    header.addAll(channels.asByteList(2));
    //   uint32_t sps;      // samples/sec
    header.addAll(frequency.asByteList(4));
    //   uint32_t srate;    // sample rate in bytes/sec (block align)
    header.addAll((frequency * channels * bitsPerSample ~/ 8).asByteList(4));
    //   uint16_t chan8;    // channels * bits/sample / 8
    header.addAll((channels * bitsPerSample ~/ 8).asByteList(2));
    //   uint16_t bps;      // bits/sample
    header.addAll(bitsPerSample.asByteList(2));
    //   char data[4];      // should be "data"
    header.addAll(utf8encoder.convert('data'));
    //   uint32_t datlen;   // length of data block
    header.addAll((bytes.length).asByteList(4));

    return (BytesBuilder(copy: false)
          ..add(header)
          ..add(bytes)
          ..add(padding == 1 ? const [0] : const []))
        .takeBytes();
  }

  int _getLCM(int a, int b) {
    return a ~/ a.gcd(b) * b;
  }
}

class _LoopFrame {
  _LoopFrame(this.index, this.remaining);
  final int index;
  int remaining;
}

class _CallFrame {
  _CallFrame(this.index, this.offsets, this.loopDepth);
  final int index;
  final List<int> offsets;
  final int loopDepth;
  int nextCall = 1;
}
