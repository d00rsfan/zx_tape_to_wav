part of 'blocks.dart';

/// Legacy TZX 1.13 block 0x16. Its length includes the four length bytes.
class C64RomBlock extends BlockBase {
  C64RomBlock(int index, ReadBuffer reader) : super(index, reader);

  int pilotLength = 0;
  int pilotWaves = 0;
  int sync1 = 0;
  int sync2 = 0;
  int zero1 = 0;
  int zero2 = 0;
  int one1 = 0;
  int one2 = 0;
  int checksum = 255;
  int finishByte1 = 0;
  int finishByte2 = 0;
  int finishData1 = 0;
  int finishData2 = 0;
  int trailingLength = 0;
  int trailingWaves = 0;
  int usedBits = 8;
  bool msbFirst = false;
  int tailMs = 0;
  Uint8List data = Uint8List(0);

  @override
  void _loadData(ReadBuffer reader) {
    final payload = TapeReader.take(
      reader,
      reader.getUint32(endian: Endian.little) - 4,
    );
    pilotLength = payload.getUint16();
    pilotWaves = payload.getUint16();
    sync1 = payload.getUint16();
    sync2 = payload.getUint16();
    zero1 = payload.getUint16();
    zero2 = payload.getUint16();
    one1 = payload.getUint16();
    one2 = payload.getUint16();
    checksum = payload.getUint8();
    if (checksum != 0 && checksum != 1 && checksum != 255) {
      throw FormatException('Invalid C64 checksum initial value $checksum');
    }
    finishByte1 = payload.getUint16();
    finishByte2 = payload.getUint16();
    finishData1 = payload.getUint16();
    finishData2 = payload.getUint16();
    trailingLength = payload.getUint16();
    trailingWaves = payload.getUint16();
    usedBits = payload.getUint8();
    msbFirst = _readBitOrder(payload);
    tailMs = payload.getUint16();
    data = payload.getUint8List(payload.getUint24());
    _validateUsedBits(usedBits, data);
    payload.requireEnd();
  }
}

/// Legacy TZX 1.13 block 0x17. Each bit is a complete low/high wave.
class C64TurboBlock extends BlockBase {
  C64TurboBlock(int index, ReadBuffer reader) : super(index, reader);

  int zero = 0;
  int one = 0;
  int extraBits = 0;
  int leadBytes = 0;
  int leadByte = 0;
  int usedBits = 8;
  bool msbFirst = false;
  int trailingBytes = 0;
  int trailingByte = 0;
  int tailMs = 0;
  Uint8List data = Uint8List(0);

  @override
  void _loadData(ReadBuffer reader) {
    final payload = TapeReader.take(
      reader,
      reader.getUint32(endian: Endian.little) - 4,
    );
    zero = payload.getUint16();
    one = payload.getUint16();
    extraBits = payload.getUint8();
    if (extraBits > 15) {
      throw FormatException('Invalid C64 additional-bit flags');
    }
    leadBytes = payload.getUint16();
    leadByte = payload.getUint8();
    usedBits = payload.getUint8();
    msbFirst = _readBitOrder(payload);
    trailingBytes = payload.getUint16();
    trailingByte = payload.getUint8();
    tailMs = payload.getUint16();
    data = payload.getUint8List(payload.getUint24());
    _validateUsedBits(usedBits, data);
    payload.requireEnd();
  }
}

bool _readBitOrder(TapeReader reader) {
  final flags = reader.getUint8();
  if (flags > 1) throw FormatException('Invalid C64 bit-order flags');
  return flags == 1;
}

void _validateUsedBits(int count, Uint8List data) {
  if (data.isNotEmpty && (count < 1 || count > 8)) {
    throw FormatException('C64 used bits must be between 1 and 8');
  }
}

Iterable<int> c64Bits(int byte, int count, bool msbFirst) sync* {
  // Even LSb-first blocks store partial final bytes in their most significant
  // bits, as specified for both legacy C64 blocks.
  for (var i = 0; i < count; i++) {
    final bit = msbFirst ? 7 - i : 8 - count + i;
    yield (byte >> bit) & 1;
  }
}
