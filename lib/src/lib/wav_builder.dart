import 'dart:convert';
import 'dart:typed_data';

import 'blocks.dart';
import 'definitions.dart';
import 'enums.dart';
import 'extensions.dart';
import 'tape_block_info.dart';
import 'writers/bass_boost_writer.dart';
import 'writers/binary_writer.dart';
import 'writers/meander_writer.dart';
import 'writers/sine_writer.dart';
import 'writers/tapir_writer.dart';

class WavBuilder {
  double _cpuTimeStamp = 0;
  double _sndTimeStamp = 0;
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
  late BinaryWriter _writer;
  final List<TapeBlockInfo> _blockInfos = [];
  final List<String> _warnings = [];

  List<TapeBlockInfo> get blockInfos => _blockInfos;
  List<String> get warnings => _warnings;

  WavBuilder(this.blocks, this.frequency, this.progress,
      {audioFilterType = AudioFilterType.heuristic}) {
    if (frequency < 11025) {
      throw new ArgumentError('Invalid frequency specified $frequency');
    }
    _writer = _determineWriter(audioFilterType);
    print('using filter $_writer');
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
    int loopRepetitions = 0;
    int? loopIndex;
    String? currentGroupName;
    int blockInfoIndex = 0;
    for (var i = 0; i < blocks.length; i++) {
      var block = blocks[i];
      if (block is LoopStartBlock) {
        loopIndex = block.index;
        loopRepetitions = block.repetitions;
      } else if (block is LoopEndBlock) {
        loopRepetitions--;
        if (loopRepetitions > 0) i = loopIndex!;
      } else if (block is JumpToBlock) {
        i += block.offset;
      } else if (block is GroupStartBlock) {
        currentGroupName = block.groupName;
      } else if (block is GroupEndBlock) {
        currentGroupName = null;
      } else {
        var startSample = _samplesWritten;
        _addBlockSoundData(block);
        var endSample = _samplesWritten;
        _blockInfos.add(TapeBlockInfo.fromBlock(
          block,
          blockInfoIndex++,
          startSample,
          endSample,
          frequency,
          groupName: currentGroupName,
        ));
        if (progress != null) {
          var percents = 100;
          if (i < blocks.length - 1) percents = ((100 / blocks.length) * i).round();
          progress!(percents);
        }
      }
    }
    _writer.flush();
    _fillHeader(_writer.bytes, frequency, bits, channels, audioFormat);
    return Uint8List.fromList(_writer.bytes);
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
        _startGeneralizedSymbol(item.t);
        for (var i = 0; i < item.d.length; i++) {
          var s = item.d[i];
          if (s == 0) break;
          _addEdge(s);
        }
      });
      if (block.tailMs > 0) _addPause(block.tailMs);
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

  // TZX generalized-data symbol flags describe the level at the *start* of
  // the symbol. Every listed pulse then ends with an edge, including the
  // first one. Applying the flag after writing that first pulse loses its
  // closing edge for flags 1-3 and gives the symbol the wrong phase.
  void _startGeneralizedSymbol(int flag) {
    switch (flag) {
      case 0:
        _currentLevel = !_currentLevel;
        break;
      case 1:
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
    _cpuTimeStamp += len * _cpuTimeBase;
    while (_sndTimeStamp < _cpuTimeStamp) {
      _writer.writeSample(lvl);
      _samplesWritten++;
      _sndTimeStamp += _sndTimeBase;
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
    _appendLevelBool(len, _currentLevel);
    _currentLevel = !_currentLevel;
  }

  void _continuePrevious(int len) {
    _appendLevelBool(len, _currentLevel);
  }

  void _addPause(int lenMs) {
    if (lenMs == 0) return;

    var v = (lenMs * (_cpuFreq / 1000)).round();
    _appendLevelBool(v, _currentLevel);

    _currentLevel = false;
  }

  void _fillHeader(List<int> bytes, int frequency, int bitsPerSample,
      int channels, int audioFormat) {
    final List<int> header = [];
    final utf8encoder = new Utf8Encoder();

    //   char riff[4];  // should be "RIFF"
    header.addAll(utf8encoder.convert('RIFF'));
    //   uint32_t len8; // file length - 8
    header.addAll((bytes.length - 8).asByteList(4));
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
    header.addAll(frequency.asByteList(4));
    //   uint16_t chan8;    // channels * bits/sample / 8
    header.addAll((channels * bitsPerSample ~/ 8).asByteList(2));
    //   uint16_t bps;      // bits/sample
    header.addAll(bitsPerSample.asByteList(2));
    //   char data[4];      // should be "data"
    header.addAll(utf8encoder.convert('data'));
    //   uint32_t datlen;   // length of data block
    header.addAll((bytes.length).asByteList(4));

    bytes.insertAll(0, header);
  }

  int _getLCM(int a, int b) {
    if (a == b) {
      return a;
    }
    var min = a;
    var max = b;
    if (a > b) {
      var temp = a;
      a = b;
      b = temp;
    }
    var mm = min * max;
    var c = max;
    while (c < mm) {
      if (c % min == 0 && c % max == 0) {
        return c;
      }
      c += max;
    }
    return mm;
  }
}
