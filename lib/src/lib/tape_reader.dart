import 'package:flutter/foundation.dart';

/// A bounded, little-endian reader. Flutter's ReadBuffer reads byte lists from
/// the backing buffer, which can extend past the end of a ByteData view.
class TapeReader extends ReadBuffer {
  TapeReader(super.data, {this.baseOffset = 0});

  final int baseOffset;
  int position = 0;

  int get offset => baseOffset + position;
  int get remaining => data.lengthInBytes - position;

  @override
  bool get hasRemaining => remaining > 0;

  void _require(int length) {
    if (length < 0 || length > remaining) {
      throw FormatException(
        'Truncated tape data: need $length bytes, have $remaining',
        null,
        offset,
      );
    }
  }

  @override
  int getUint8() {
    _require(1);
    return data.getUint8(position++);
  }

  @override
  int getUint16({Endian? endian}) {
    _require(2);
    final value = data.getUint16(position, endian ?? Endian.little);
    position += 2;
    return value;
  }

  @override
  int getUint32({Endian? endian}) {
    _require(4);
    final value = data.getUint32(position, endian ?? Endian.little);
    position += 4;
    return value;
  }

  @override
  Uint8List getUint8List(int length) {
    _require(length);
    final result = data.buffer.asUint8List(
      data.offsetInBytes + position,
      length,
    );
    position += length;
    return result;
  }

  static TapeReader take(ReadBuffer reader, int length) {
    final offset = reader is TapeReader ? reader.offset : 0;
    return TapeReader(
      ByteData.sublistView(reader.getUint8List(length)),
      baseOffset: offset,
    );
  }

  void requireEnd() {
    if (hasRemaining) {
      throw FormatException(
        'Block length mismatch: $remaining unconsumed bytes',
        null,
        offset,
      );
    }
  }
}

extension TapeFields on ReadBuffer {
  int getUint24() => getUint8() | (getUint8() << 8) | (getUint8() << 16);

  int getInt16() => getUint16(endian: Endian.little).toSigned(16);
}
