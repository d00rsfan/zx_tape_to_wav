import 'binary_writer.dart';

/// Pass-through writer used when [AudioFilterType.none] is selected: emits
/// each rectangular half-period verbatim, producing an unfiltered square wave
/// (meander). Exists as a sibling of [BassBoostWriter], [SineWriter] and
/// [TapirWriter] so all four filter strategies have a dedicated class — no
/// behavioural difference from instantiating [BinaryWriter] directly.
class MeanderWriter extends BinaryWriter {
  MeanderWriter();
}
