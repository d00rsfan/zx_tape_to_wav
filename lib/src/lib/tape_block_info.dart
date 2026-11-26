import 'blocks.dart';

/// Location and metadata of one block in the rendered WAV.
class TapeBlockInfo {
  /// Zero-based position in the rendered block list, including repeated visits.
  final int index;

  /// Display label for the block, such as Program, Data, Tone, or Pause.
  final String typeName;

  /// Program name or enclosing group name when available.
  final String? title;

  /// Payload size in bytes, or symbol count for generalized data.
  final int? dataLength;

  /// Whether this block is a Spectrum file header or a named ZX81 program.
  final bool isHeader;

  /// Number of PCM samples preceding this block in the WAV data chunk.
  final int sampleOffset;

  /// Time from the start of the audio to the first sample of this block.
  final Duration timeOffset;

  /// Playback time occupied by this block at the selected sample rate.
  final Duration duration;

  /// Creates metadata for a block at the given sample and time offsets.
  TapeBlockInfo({
    required this.index,
    required this.typeName,
    this.title,
    this.dataLength,
    this.isHeader = false,
    required this.sampleOffset,
    required this.timeOffset,
    required this.duration,
  });

  /// Derives metadata from a parsed block and its half-open PCM sample range.
  factory TapeBlockInfo.fromBlock(
    BlockBase block,
    int index,
    int startSample,
    int endSample,
    int frequency, {
    String? groupName,
  }) {
    String typeName;
    String? title = groupName;
    int? dataLength;
    bool isHeader = false;

    if (block is DataBlock) {
      final data = block.data;
      isHeader =
          block is! PureDataBlock &&
          data.length == 19 &&
          data[0] == 0 &&
          data[1] <= 3;

      if (isHeader && data.length >= 12) {
        final headerType = data[1];
        final fileName = String.fromCharCodes(data.sublist(2, 12)).trimRight();
        final headerTypeName = _headerTypeName(headerType);
        typeName = headerTypeName;
        title = fileName;
      } else {
        typeName = 'Data';
      }
      dataLength = data.length;
    } else if (block is Zx81DataBlock) {
      typeName = 'Program';
      title = block.programName;
      dataLength = block.data.length;
      isHeader = true;
    } else if (block is PureToneBlock) {
      typeName = 'Tone';
    } else if (block is PulseSequenceBlock) {
      typeName = 'Pulses';
    } else if (block is PauseOrStopTheTapeBlock) {
      typeName = 'Pause';
    } else if (block is GeneralizedDataBlock) {
      typeName = 'Data';
      dataLength = block.symbolCount;
    } else if (block is DirectRecordingBlock) {
      typeName = 'Direct Recording';
      dataLength = block.data.length;
    } else if (block is CswRecordingBlock) {
      typeName = 'CSW Recording';
    } else if (block is C64RomBlock) {
      typeName = 'C64 ROM Data';
      dataLength = block.data.length;
    } else if (block is C64TurboBlock) {
      typeName = 'C64 Turbo Data';
      dataLength = block.data.length;
    } else if (block is StopIf48KBlock) {
      typeName = 'Stop (48K)';
    } else if (block is SetSignalLevelBlock) {
      typeName = 'Signal Level';
    } else {
      typeName = 'Unknown';
    }

    final durationSamples = endSample - startSample;
    final timeOffsetUs = (startSample * 1000000) ~/ frequency;
    final durationUs = (durationSamples * 1000000) ~/ frequency;

    return TapeBlockInfo(
      index: index,
      typeName: typeName,
      title: title,
      dataLength: dataLength,
      isHeader: isHeader,
      sampleOffset: startSample,
      timeOffset: Duration(microseconds: timeOffsetUs),
      duration: Duration(microseconds: durationUs),
    );
  }

  static String _headerTypeName(int headerType) {
    switch (headerType) {
      case 0:
        return 'Program';
      case 1:
        return 'Number Array';
      case 2:
        return 'Character Array';
      case 3:
        return 'Code';
      default:
        return 'Header';
    }
  }
}
