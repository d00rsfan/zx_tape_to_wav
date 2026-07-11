import 'package:flutter/foundation.dart';
import 'package:zx_tape_to_wav_x/src/lib/enums.dart';
import 'package:zx_tape_to_wav_x/src/lib/tape_conversion_result.dart';
import 'package:zx_tape_to_wav_x/src/lib/wav_builder.dart';

import 'lib/blocks.dart';

class ZxTape {
  ReadBuffer? _reader;

  final List<BlockBase> _blocks = [];

  var _tapeType = TapeType.unknown;

  /// A type of source byte array (TAP, TZX or ZX81 .P)
  TapeType get tapeType => _tapeType;

  /// Static method of creating an instance of ZxTape object.
  /// Incoming byte array must be specified.
  ///
  /// [fileName] is optional but required to recognize ZX81 .p/.81 files:
  /// they carry no magic bytes, so detection relies on the extension plus a
  /// plausibility check of the E_LINE system variable. For .p files the name
  /// is also encoded onto the tape as the ZX81 program name.
  static Future<ZxTape> create(Uint8List bytes, {String? fileName}) async {
    var tape = ZxTape._create(bytes.buffer.asByteData(), fileName);
    return tape;
  }

  final ByteData _data;
  final String? _fileName;

  ZxTape._create(this._data, [this._fileName]) {
    _tapeType = _detectTapeType(_data, _fileName);
  }

  Future _load() async {
    if (_tapeType == TapeType.unknown) {
      throw new ArgumentError('Incompatible data format.');
    }

    _reader = ReadBuffer(_data);

    if (_tapeType == TapeType.p) {
      // A .p file is a single continuous stream. The loader stops by itself
      // once the region announced by E_LINE has arrived, so any bytes past
      // it are padding and are not played.
      _blocks.add(Zx81DataBlock(0, _reader!,
          name: Zx81DataBlock.encodeName(_fileName),
          dataLength: _pFileDataLength(_data)));
      _blocks.add(PauseOrStopTheTapeBlock(1, _reader!, duration: 2000));
      return;
    }

    // skipping headers
    switch (_tapeType) {
      case TapeType.tzx:
        // skipping header, setting zero position for rich data
        _reader!.getUint8List(10);
        break;
      default:
        break;
    }

    var index = 0;
    while (_reader!.hasRemaining) {
      var block = await _readBlock(index);
      if (block != null) {
        _blocks.add(block);
        index++;
      }
    }
    _blocks.add(PauseOrStopTheTapeBlock(index, _reader!, duration: 2000));
  }

  /// Returns WAV content as array of bytes.
  Future<Uint8List> toWavBytes(
      {int frequency = 44100,
      audioFilterType = AudioFilterType.heuristic,
      Function(int percents)? progress}) async {
    if (_blocks.isEmpty) await _load();

    var builder = WavBuilder(_blocks, frequency, progress,
        audioFilterType: audioFilterType);
    return builder.toBytes();
  }

  /// Returns WAV content and block metadata.
  Future<TapeConversionResult> toWavBytesWithBlocks(
      {int frequency = 44100,
      audioFilterType = AudioFilterType.heuristic,
      Function(int percents)? progress}) async {
    if (_blocks.isEmpty) await _load();

    var builder = WavBuilder(_blocks, frequency, progress,
        audioFilterType: audioFilterType);
    var wavBytes = builder.toBytes();
    return TapeConversionResult(wavBytes, builder.blockInfos,
        warnings: builder.warnings);
  }

  static TapeType _detectTapeType(ByteData data, String? fileName) {
    try {
      // checking zx81 .p — no magic bytes, so only ever attempted when the
      // file name says so, and confirmed by an E_LINE plausibility check
      if (_hasPFileExtension(fileName) && _isValidPFile(data)) {
        return TapeType.p;
      }
      // checking tzx
      var reader = ReadBuffer(data);
      var magic = reader.getInt64();
      if (magic == 0x1a2165706154585a) {
        return TapeType.tzx;
      }
      // checking tap
      reader = ReadBuffer(data);
      var testBlock = DataBlock(0, reader);
      if (testBlock.isCheckSumValid) return TapeType.tap;
    } catch (_) {
      // Detection failed — fall through to return unknown
    }

    return TapeType.unknown;
  }

  static bool _hasPFileExtension(String? fileName) {
    var name = fileName?.toLowerCase();
    if (name == null) return false;
    return name.endsWith('.p') || name.endsWith('.81');
  }

  // A .p file is the ZX81 memory dump from 0x4009 up to (exclusively) the
  // address held by the E_LINE system variable, which sits at 0x4014 and
  // therefore at file offset 11. A plausible file spans at least the whole
  // system variables area (0x4009..0x407C) and is no shorter than the
  // region E_LINE announces.
  static const int _pFileOrg = 0x4009;
  static const int _pFileELineOffset = 0x4014 - _pFileOrg;
  static const int _pFileMinLength = 0x407d - _pFileOrg;

  static bool _isValidPFile(ByteData data) {
    if (data.lengthInBytes < _pFileMinLength) return false;
    var length = _pFileDataLength(data);
    return length >= _pFileMinLength && length <= data.lengthInBytes;
  }

  static int _pFileDataLength(ByteData data) =>
      data.getUint16(_pFileELineOffset, Endian.little) - _pFileOrg;

  Future<BlockBase?> _readBlock(int index) async {
    var reader = _reader!;

    switch (_tapeType) {
      case TapeType.tap:
        return DataBlock(index, reader);
      case TapeType.tzx:
        var blockType = reader.getUint8();
        switch (blockType) {
          // case 0x0:
          //   return null;
          case 0x10:
            return StandardSpeedDataBlock(index, reader);
          case 0x11:
            return TurboSpeedDataBlock(index, reader);
          case 0x12:
            return PureToneBlock(index, reader);
          case 0x13:
            return PulseSequenceBlock(index, reader);
          case 0x14:
            return PureDataBlock(index, reader);
          case 0x19:
            return GeneralizedDataBlock(index, reader);
          case 0x20:
          case 0x2A:
            return PauseOrStopTheTapeBlock(index, reader);
          case 0x21:
            return GroupStartBlock(index, reader);
          case 0x22:
            return GroupEndBlock(index, reader);
          case 0x23:
            return JumpToBlock(index, reader);
          case 0x24:
            return LoopStartBlock(index, reader);
          case 0x25:
            return LoopEndBlock(index, reader);
          case 0x28:
            return SelectBlock(index, reader);
          case 0x30:
            return TextDescriptionBlock(index, reader);
          case 0x31:
            return MessageBlock(index, reader);
          case 0x32:
            return ArchiveInfoBlock(index, reader);
          case 0x33:
            return HardwareTypeBlock(index, reader);
          case 0x35:
            return CustomInfoBlock(index, reader);
          case 0x5A:
            return GlueBlock(index, reader);
          default:
            throw new ArgumentError(
                'Unexpected type 0x${blockType.toRadixString(16)} of block #$index');
        }
      default:
        return null;
    }
  }
}
