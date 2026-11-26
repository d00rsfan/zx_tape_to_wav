import 'package:flutter/foundation.dart';
import 'package:zx_tape_to_wav_x/src/lib/enums.dart';
import 'package:zx_tape_to_wav_x/src/lib/tape_conversion_result.dart';
import 'package:zx_tape_to_wav_x/src/lib/wav_builder.dart';

import 'lib/blocks.dart';
import 'lib/tape_reader.dart';
import 'lib/tzx_playback_options.dart';

/// A tape image that can be rendered to WAV audio with optional block timings.
class ZxTape {
  final List<BlockBase> _blocks = [];
  bool _loaded = false;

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
    var tape = ZxTape._create(
      ByteData.sublistView(Uint8List.fromList(bytes)),
      fileName,
    );
    return tape;
  }

  final ByteData _data;
  final String? _fileName;

  ZxTape._create(this._data, [this._fileName]) {
    _tapeType = _detectTapeType(_data, _fileName);
  }

  void _load() {
    if (_tapeType == TapeType.unknown) {
      throw new ArgumentError('Incompatible data format.');
    }

    final reader = TapeReader(_data);
    // Commit only a complete parse. A failed conversion can be retried without
    // rendering the prefix that happened to parse successfully.
    final parsed = <BlockBase>[];

    if (_tapeType == TapeType.p) {
      // A .p file is a single continuous stream. The loader stops by itself
      // once the region announced by E_LINE has arrived, so any bytes past
      // it are padding and are not played.
      parsed.add(
        Zx81DataBlock(
          0,
          reader,
          name: Zx81DataBlock.encodeName(_fileName),
          dataLength: _pFileDataLength(_data),
        ),
      );
    } else {
      if (_tapeType == TapeType.tzx) {
        reader.getUint8List(8);
        final major = reader.getUint8();
        final minor = reader.getUint8();
        if (major != 1) {
          throw FormatException(
            'Unsupported TZX version $major.$minor',
            null,
            8,
          );
        }
      }
      while (reader.hasRemaining) {
        final index = parsed.length;
        final offset = reader.offset;
        final id = _tapeType == TapeType.tzx ? reader.getUint8() : null;
        try {
          parsed.add(
            id == null
                ? DataBlock(index, reader)
                : _readTzxBlock(index, id, reader),
          );
        } on FormatException catch (error) {
          final type = id == null
              ? 'TAP'
              : 'TZX 0x${id.toRadixString(16).padLeft(2, '0')}';
          throw FormatException(
            '$type block #$index at byte $offset: ${error.message}',
            null,
            error.offset ?? offset,
          );
        }
      }
    }
    _blocks.addAll(parsed);
    _loaded = true;
  }

  /// Returns unsigned 8-bit mono PCM WAV content. [frequency] is the PCM sample
  /// rate in Hz (48000 by default); 44100 is also supported.
  Future<Uint8List> toWavBytes({
    int frequency = 48000,
    AudioFilterType audioFilterType = AudioFilterType.heuristic,
    TzxPlaybackOptions tzxOptions = const TzxPlaybackOptions(),
    Function(int percents)? progress,
  }) async {
    if (!_loaded) _load();

    var builder = WavBuilder(
      _blocks,
      frequency,
      progress,
      audioFilterType: audioFilterType,
      tzxOptions: tzxOptions,
      appendTrailingPause: true,
    );
    return builder.toBytes();
  }

  /// Returns WAV content and block metadata.
  Future<TapeConversionResult> toWavBytesWithBlocks({
    int frequency = 48000,
    AudioFilterType audioFilterType = AudioFilterType.heuristic,
    TzxPlaybackOptions tzxOptions = const TzxPlaybackOptions(),
    Function(int percents)? progress,
  }) async {
    if (!_loaded) _load();

    var builder = WavBuilder(
      _blocks,
      frequency,
      progress,
      audioFilterType: audioFilterType,
      tzxOptions: tzxOptions,
      appendTrailingPause: true,
    );
    var wavBytes = builder.toBytes();
    return TapeConversionResult(
      wavBytes,
      builder.blockInfos,
      warnings: builder.warnings,
    );
  }

  static TapeType _detectTapeType(ByteData data, String? fileName) {
    try {
      // checking zx81 .p — no magic bytes, so only ever attempted when the
      // file name says so, and confirmed by an E_LINE plausibility check
      if (_hasPFileExtension(fileName) && _isValidPFile(data)) {
        return TapeType.p;
      }
      // checking tzx
      if (data.lengthInBytes >= 8 &&
          data.getUint64(0, Endian.little) == 0x1a2165706154585a) {
        return TapeType.tzx;
      }
      // checking tap
      var reader = TapeReader(data);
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

  BlockBase _readTzxBlock(int index, int blockType, TapeReader reader) {
    switch (blockType) {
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
      case 0x15:
        return DirectRecordingBlock(index, reader);
      case 0x16:
        return C64RomBlock(index, reader);
      case 0x17:
        return C64TurboBlock(index, reader);
      case 0x18:
        return CswRecordingBlock(index, reader);
      case 0x19:
        return GeneralizedDataBlock(index, reader);
      case 0x20:
        return PauseOrStopTheTapeBlock(index, reader);
      case 0x2A:
        return StopIf48KBlock(index, reader);
      case 0x2B:
        return SetSignalLevelBlock(index, reader);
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
      case 0x26:
        return CallSequenceBlock(index, reader);
      case 0x27:
        return ReturnFromSequenceBlock(index, reader);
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
      case 0x34:
        return EmulationInfoBlock(index, reader);
      case 0x35:
        return CustomInfoBlock(index, reader);
      case 0x40:
        return SnapshotBlock(index, reader);
      case 0x5A:
        return GlueBlock(index, reader);
      default:
        if (blockType < 0x10) {
          throw FormatException(
            'Unsupported TZX block ID 0x${blockType.toRadixString(16).padLeft(2, '0')}',
          );
        }
        return ExtensionBlock(index, reader, blockType);
    }
  }
}
