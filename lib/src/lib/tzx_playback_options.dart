import 'blocks.dart' show SelectInfo;

/// Returns a zero-based choice from a TZX selection menu. Offsets in each
/// choice are relative to [blockIndex], including metadata blocks.
typedef TzxSelectBlock = int Function(int blockIndex, List<SelectInfo> choices);

/// Policies for rendering an interactive tape to a finite WAV file.
class TzxPlaybackOptions {
  /// Creates a playback policy with optional menu, stop, and conversion limits.
  const TzxPlaybackOptions({
    this.selectBlock,
    this.stopAtStopBlock = false,
    this.is48K = false,
    this.maxBlockVisits = 1000000,
    this.maxSignalOperations = 20000000,
    this.maxDuration = const Duration(hours: 1),
  });

  /// Defaults to the first choice, with a conversion warning.
  final TzxSelectBlock? selectBlock;

  /// By default stop markers are reported as warnings and conversion continues.
  /// Enable this to end the WAV at the first applicable stop marker.
  final bool stopAtStopBlock;

  /// Whether the conditional 0x2A stop marker applies to the target machine.
  final bool is48K;

  /// Finite execution limits protect against cyclic or excessively large tapes.
  /// Increase these explicitly when converting a known, longer recording.
  final int maxBlockVisits;

  /// Maximum number of signal operations the renderer may process.
  final int maxSignalOperations;

  /// Maximum duration of the generated audio, including the trailing pause.
  final Duration maxDuration;
}
