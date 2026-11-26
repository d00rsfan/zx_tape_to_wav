import 'dart:typed_data';

import 'tape_block_info.dart';

/// Audio, block timings, and diagnostics from one tape conversion.
class TapeConversionResult {
  /// Complete RIFF/WAVE file containing unsigned 8-bit mono PCM audio.
  final Uint8List wavBytes;

  /// Blocks in playback order, including the generated trailing pause.
  final List<TapeBlockInfo> blocks;

  /// Nonfatal conversion diagnostics, such as skipped blocks or default menu choices.
  final List<String> warnings;

  /// Creates a result with the rendered audio and its block metadata.
  TapeConversionResult(this.wavBytes, this.blocks, {this.warnings = const []});
}
