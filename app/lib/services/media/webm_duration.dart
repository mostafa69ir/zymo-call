import 'dart:typed_data';

/// Chrome and Firefox record WebM without a length (the Duration field is
/// missing), so browsers report the length as "Infinity" and the player can't
/// start. This writes [durationMs] into the file's Segment Info, the same fix
/// the common "fix-webm-duration" script makes. Any other file, or a WebM that
/// can't be read, comes back unchanged.
Uint8List fixWebmDuration(Uint8List data, int durationMs) {
  try {
    return _fix(data, durationMs) ?? data;
  } catch (_) {
    return data;
  }
}

class _VInt {
  const _VInt(this.value, this.length, this.unknown);
  final int value;
  final int length;
  final bool unknown;
}

_VInt _readSize(Uint8List b, int p) {
  final first = b[p];
  var length = 1;
  var mask = 0x80;
  while (length <= 8 && (first & mask) == 0) {
    mask >>= 1;
    length++;
  }
  if (length > 8) throw const FormatException('bad size');
  // Plain arithmetic, not bit shifts: on the web ints are JavaScript numbers
  // and shifts only keep 32 bits.
  var value = first & (mask - 1);
  var allOnes = value == mask - 1;
  for (var i = 1; i < length; i++) {
    value = value * 256 + b[p + i];
    if (b[p + i] != 0xff) allOnes = false;
  }
  // All value bits set means "unknown size" (live recordings use it).
  return _VInt(value, length, allOnes);
}

/// Element ID (keeps its marker bits) and how many bytes it takes.
(int, int) _readId(Uint8List b, int p) {
  final first = b[p];
  var length = 1;
  var mask = 0x80;
  while (length <= 4 && (first & mask) == 0) {
    mask >>= 1;
    length++;
  }
  if (length > 4) throw const FormatException('bad id');
  var id = 0;
  for (var i = 0; i < length; i++) {
    id = id * 256 + b[p + i];
  }
  return (id, length);
}

Uint8List _encodeSize(int value, int length) {
  final out = Uint8List(length);
  var v = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = v % 256;
    v = v ~/ 256;
  }
  out[0] |= 0x80 >> (length - 1);
  return out;
}

/// Largest size that fits in [length] bytes (all-ones is reserved for "unknown").
int _maxForLength(int length) {
  if (length >= 7) return 9007199254740991; // 2^53 - 1: more than any chat file
  var max = 1;
  for (var i = 0; i < 7 * length; i++) {
    max *= 2;
  }
  return max - 2;
}

Uint8List? _fix(Uint8List b, int durationMs) {
  const ebmlId = 0x1A45DFA3;
  const segmentId = 0x18538067;
  const infoId = 0x1549A966;
  const timecodeScaleId = 0x2AD7B1;
  const durationId = 0x4489;

  final n = b.length;
  if (n < 32 || durationMs <= 0) return null;

  // EBML header, then the Segment.
  var (id, idLen) = _readId(b, 0);
  if (id != ebmlId) return null;
  final header = _readSize(b, idLen);
  var p = idLen + header.length + header.value;

  (id, idLen) = _readId(b, p);
  if (id != segmentId) return null;
  final segSizePos = p + idLen;
  final seg = _readSize(b, segSizePos);
  var q = segSizePos + seg.length;
  final segEnd = seg.unknown ? n : (q + seg.value < n ? q + seg.value : n);

  while (q < segEnd) {
    final (eid, el) = _readId(b, q);
    final es = _readSize(b, q + el);
    final dataStart = q + el + es.length;
    if (eid == infoId) {
      final infoEnd = dataStart + es.value;
      var r = dataStart;
      var scale = 1000000;
      int? durPos;
      var durLen = 0;
      while (r < infoEnd) {
        final (cid, cl) = _readId(b, r);
        final cs = _readSize(b, r + cl);
        final cd = r + cl + cs.length;
        if (cid == timecodeScaleId) {
          var v = 0;
          for (var i = 0; i < cs.value; i++) {
            v = v * 256 + b[cd + i];
          }
          if (v > 0) scale = v;
        } else if (cid == durationId) {
          durPos = cd;
          durLen = cs.value;
        }
        r = cd + cs.value;
      }
      final value = durationMs * 1000000.0 / scale;

      // A Duration is there but empty or 0: overwrite it in place.
      if (durPos != null) {
        if (durLen != 4 && durLen != 8) return null;
        final out = Uint8List.fromList(b);
        final view = ByteData.sublistView(out);
        if (durLen == 8) {
          view.setFloat64(durPos, value, Endian.big);
        } else {
          view.setFloat32(durPos, value, Endian.big);
        }
        return out;
      }

      // No Duration: add one at the end of Info.
      final element = Uint8List(11);
      element[0] = 0x44;
      element[1] = 0x89;
      element[2] = 0x88; // size 8
      ByteData.sublistView(element).setFloat64(3, value, Endian.big);
      final newSize = es.value + element.length;
      final sizeBytes = newSize <= _maxForLength(es.length) ? _encodeSize(newSize, es.length) : _encodeSize(newSize, 8);
      final delta = element.length + sizeBytes.length - es.length;

      final out = BytesBuilder(copy: false)
        ..add(Uint8List.sublistView(b, 0, q + el))
        ..add(sizeBytes)
        ..add(Uint8List.sublistView(b, dataStart, infoEnd))
        ..add(element)
        ..add(Uint8List.sublistView(b, infoEnd));
      final result = out.toBytes();
      if (!seg.unknown) {
        final newSeg = seg.value + delta;
        if (newSeg <= _maxForLength(seg.length)) {
          result.setRange(segSizePos, segSizePos + seg.length, _encodeSize(newSeg, seg.length));
        }
      }
      return result;
    }
    if (es.unknown) break;
    q = dataStart + es.value;
  }
  return null;
}
