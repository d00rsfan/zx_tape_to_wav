import 'dart:typed_data';

class BinaryWriter {
  final BytesBuilder _chunks = BytesBuilder(copy: false);
  Uint8List _buffer = Uint8List(65536);
  int _position = 0;

  Uint8List get bytes =>
      (BytesBuilder(copy: false)
            ..add(_chunks.toBytes())
            ..add(Uint8List.sublistView(_buffer, 0, _position)))
          .takeBytes();

  BinaryWriter();

  void writeSample(int sample) {
    var v8 = ((sample >> 8) + 128).round();
    _buffer[_position++] = v8;
    if (_position == _buffer.length) {
      _chunks.add(_buffer);
      _buffer = Uint8List(65536);
      _position = 0;
    }
  }

  void flush() {}
}
