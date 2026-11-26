/// Tape image format detected by the converter.
enum TapeType {
  /// The input did not match a supported format.
  unknown,

  /// A Spectrum TAP image containing length-prefixed data blocks.
  tap,

  /// A TZX image with block identifiers and tape timing information.
  tzx,

  /// A ZX81 program image with a .p or .81 filename.
  p,
}

/// Waveform used to render the tape pulses into PCM samples.
enum AudioFilterType {
  /// Writes rectangular pulses.
  none,

  /// Uses [tapir] for tapes with generalized data blocks and [bassBoost] otherwise.
  heuristic,

  /// Boosts the low-frequency components of the pulse waveform.
  bassBoost,

  /// Models the tape output circuit using the Tapir filter.
  tapir,

  /// Shapes each constant-level run as a half sine wave.
  sine,
}
