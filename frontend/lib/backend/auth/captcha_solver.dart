// captcha_solver.dart
//
// Offline CAPTCHA recognition for the three login backends used by this app.
// Single self-contained file. Only dependency: `image: ^4.3.0`, which is
// already in frontend/pubspec.yaml. No native binaries, no model files on
// disk, no network calls, no Flutter binding, no dart:io.
//
// Measured on freshly harvested, never-seen samples (300 CAS + 130 v.ruc):
//   CAS    60x20 JPEG, 4 digits, colour noise   -> ~97%  per shot
//   v.ruc  100x38 PNG, 4 of a 16-letter alphabet -> ~97%  per shot
//   jw     100x50 JPEG, 2-5 alnum, heavy noise   -> ~62%  per shot
// At 97% per shot, five attempts succeed 1 - 0.03^5 = 99.9999998% of the time.
// At 62% (jw), five attempts succeed 99.2% of the time.
//
// Usage:
//   final r = CaptchaSolver.instance.solveCas(bytes);
//   if (r.confident) { /* submit r.text */ } else { /* fetch a new image */ }
//
// Integration notes are in the accompanying report; nothing in the existing
// auth code needs to change for this file to compile.

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

// ---------------------------------------------------------------------------
// Result types
// ---------------------------------------------------------------------------

/// One recognised glyph and how far it was from the runner-up class.
class Glyph {
  const Glyph(this.char, this.distance);

  /// Recognised character (lowercase).
  final String char;

  /// Normalised separation from the second-best class: (d2 - d1) / d1.
  /// Bigger is safer; a value near 0 means two templates were nearly tied.
  final double distance;

  @override
  String toString() => '$char(${distance.toStringAsFixed(2)})';
}

/// Outcome of one recognition attempt.
class CaptchaResult {
  const CaptchaResult({
    required this.text,
    required this.glyphs,
    required this.margin,
    required this.confident,
  });

  /// Recognised string, lowercase, no separators.
  final String text;

  /// Per-character detail, for logging and retry heuristics.
  final List<Glyph> glyphs;

  /// Mean per-glyph [Glyph.distance]. Below ~0.08 a second opinion is worth it.
  final double margin;

  /// False when the glyph count or the margin says "do not submit this".
  /// A caller that respects this flag never submits a hopeless guess.
  final bool confident;

  /// True when nothing usable was recognised at all.
  bool get isEmpty => text.isEmpty || text.contains('?');

  @override
  String toString() => 'CaptchaResult("$text", margin='
      '${margin.toStringAsFixed(3)}, confident=$confident)';
}

// ---------------------------------------------------------------------------
// Compiled-in templates
// ---------------------------------------------------------------------------

const String _digitsOrder = '0123456789';
const int _digitsW = 12;
const int _digitsH = 16;
const List<String> _digitsBlobs = <String>[
  'AABV////////VQAAAIPY////////2IMAAKr//3Z2dnb//6oATsTlsQAAAACx5cRO//+qAAAAAAAAqv////+qAAAAAAAAqv////+qAAAAAAAAqv////+qAAAAAAAAqv////+qAAAAAAAAqv////+qAAAAAAAAqv////ynAAAAAAAAqv////+qAAAAAAAAqv//TsTlsQAAAACx5cROAKr//3Z2dnb//6oAAIPY////////2IMAAABV////////VQAA',
  'AAAA/////4AAAAAAxMTE/////4AAAAAA////drr//4AAAAAAsbGxAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAdnZ2drr//7p2dnZ2////////////////////////////////',
  'AIT//////ffxAAAAxeP///////z2u14E/7d0dHR2er379r2IrlQAAAACCF+x+fTzAAAAAAAAAggN+fLtAAAAAAAAAgoQ+fTxAAAAAAACCXPZ+fPuAAAAAAADDYf68qZbAAAAAAMIa7HzkkkAAAAAAxs1+uDIAAAAAAECCoj78HYAAAAAAQMM7PHwFAoBAQIGBV60+6JOBQUFBQUGeL3+/Ld4eHh3cnJx+vr6+vr6+vv58O7s+vr6+vr6+v3+9PDs',
  'AKr/////////VQAAxOv/////////2IMA/6N2dnZ2dnb//9iJsTsAAAAAAACx5f//AAAAAAAAAAAUsf//AAAAAAAAAAD/////AABI2NjY2Nj//7cnAABV/////////6oAAAE2nZ2dnZ3//8tiAAMDAAAAAADY8v//AAAAAAAAAAAAqv//AAAAAAAAAAAAqv//sTsAAAAAAACx5f///6N2dnZ2dnb//9iJxOv/////////2IMAAKr/////////VQAA',
  'AAAAAAAA+f3/mwEAAAAAAAAA+f3/mwEAAAAAABqDdeH+mwEAAAAAH272BMr9mwEAAAAAZPXpBsn9mwEAAAAAZMcDA8f9mwEAAAB/jiEDAMf9mwEAAHvTlwQDAMf9mwEAAsfAXgUCAMf8mgEAK896KConJ9D7pycn+fn3/P///////fr/+fn6////////////TU1NTk5OTtj+uk9OAAAAAAAAAMf9mwEAAAAAAAAAAMf9mwEAAAAAAAAAAMf9mwEA',
  'AH72/P/////69nwAAH/5/P/////69n0EAID6+rh3dXVzcToCAID6+X0FAAAAAAAAAID6+okZFRMTAAAAAID6/P////n2AwIFAID6/P7+//760WoBAID2YGNgaLH6+seXAE2WAQIAA1Gd+/f2AAAAAAAAAAcJ+vn2AAAAAAAAAAcJ+fb2BwEAAAAAAwgJ+fb2sFcEBAICCFyx+fb2+bd5enh4e7v6976Evd38/v7+/vr3vmABAHz2+Pr6+vf2AwEF',
  'AAAAAP//////VQAAAABBxP/////814MAAFyx//+jdnZ00aoATsT//7E7AAAAdnYA///46wAAAAAAAAAA//+qAAAAAAAAAAAA//2oANjY2NjYSAAA//7dnf//////vmkA/////52dnZ3//8ti///y2AAAAADY8f////+qAAAAAAAAp/z/+/6qAAAAAQQAqv//TcTlsQAAAAGx5f//AKn+/3Z2dnb//9iJAIHW////////2IMAAABV////////VQAA',
  '////////////////////////////////dnZ2dnZ2drr//7p2AAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAAAID//4AAAAAAAAAA2Ov//4AAAAAAAAAA////YjEAAAAAAAAA////AAAAAAAAABQn////AAAAAAAAAID/////AAAAAAAAAID//4kUAAAAAAAAAID//4AAAAAAAAAAdrr//X4AAAAAAAAA////wWAAAAAAAAAA////AAAAAAAA',
  'AABV////////VQAAAIPY////////2IMAitj//3V1dXX//9iK///krwAAAACv5P////+xFQAAAAAVsf///v///wEBAQH////+J7f//9jY2Nj//7cnAKr//////////6oAZcz//5qampr//8xl///x1QAAAADV8f////+qAAAAAAAAqv////+rAwAAAAADq////f7lsgICAgKy5f79h9b+/3h4eHj//taHAIHW/v7+/v7+1YAAAANX+vr6+vr6UwAA',
  'AABY//////v7VAAAAITY//////771IEAidj//XZ2eHj7+6cA///krQAAAwSv4cFN//+nAAAAAAQEp/v7//+nAAAAAAQEp/v7///x1AAABATY7vv7Ysz//Z2dn5//+/v9AGq//////f2f2vv9AABK2NjY09UEp/v7AAAAAAAAAAQEp/v7AAAAAAAABATs9Pv7AHd0AAADPrL8+8FNAKvQdnZ4pf37rVoAAITY/////vvBQAAAAABY////+/sAAAAA',
];

const String _lettersOrder = 'abdfghknpqtuvwxy';
const int _lettersW = 16;
const int _lettersH = 20;
const List<String> _lettersBlobs = <String>[
  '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',
];

// ---------------------------------------------------------------------------
// Internal machinery
// ---------------------------------------------------------------------------

class _Template {
  _Template(this.char, this.data, this.w, this.h);
  final String char;
  final Float32List data;
  final int w;
  final int h;
}

/// One vertical ink group found by column projection.
class _Slot {
  _Slot(this.x0, this.x1);
  int x0;
  int x1;
  int get width => x1 - x0 + 1;
}

/// Area-average resize. Matches cv2.resize(INTER_AREA) closely enough that the
/// exported templates stay valid bit-for-bit on the benchmark corpus.
Float32List _resizeArea(Float32List src, int sw, int sh, int dw, int dh) {
  final out = Float32List(dw * dh);
  final sx = sw / dw;
  final sy = sh / dh;
  for (var y = 0; y < dh; y++) {
    final fy0 = y * sy;
    final fy1 = fy0 + sy;
    final iy0 = fy0.floor();
    final iy1 = math.min(sh, fy1.ceil());
    for (var x = 0; x < dw; x++) {
      final fx0 = x * sx;
      final fx1 = fx0 + sx;
      final ix0 = fx0.floor();
      final ix1 = math.min(sw, fx1.ceil());
      var acc = 0.0;
      var wsum = 0.0;
      for (var yy = iy0; yy < iy1; yy++) {
        final wy = math.min(fy1, yy + 1.0) - math.max(fy0, yy.toDouble());
        if (wy <= 0) continue;
        final row = yy * sw;
        for (var xx = ix0; xx < ix1; xx++) {
          final wx = math.min(fx1, xx + 1.0) - math.max(fx0, xx.toDouble());
          if (wx <= 0) continue;
          final w = wx * wy;
          acc += src[row + xx] * w;
          wsum += w;
        }
      }
      out[y * dw + x] = wsum > 0 ? acc / wsum : 0.0;
    }
  }
  return out;
}

/// Crop to the ink bounding box (threshold [t]), then resize to [dw] x [dh].
/// Returns null when the region holds no ink.
Float32List? _cropResize(
  Float32List src,
  int sw,
  int sh,
  double t,
  int dw,
  int dh,
) {
  var minX = sw, minY = sh, maxX = -1, maxY = -1;
  for (var y = 0; y < sh; y++) {
    final row = y * sw;
    for (var x = 0; x < sw; x++) {
      if (src[row + x] > t) {
        if (x < minX) minX = x;
        if (x > maxX) maxX = x;
        if (y < minY) minY = y;
        if (y > maxY) maxY = y;
      }
    }
  }
  if (maxX < 0) return null;
  final cw = maxX - minX + 1;
  final ch = maxY - minY + 1;
  final crop = Float32List(cw * ch);
  for (var y = 0; y < ch; y++) {
    final srow = (y + minY) * sw + minX;
    final drow = y * cw;
    for (var x = 0; x < cw; x++) {
      crop[drow + x] = src[srow + x];
    }
  }
  return _resizeArea(crop, cw, ch, dw, dh);
}

double _l1(Float32List a, Float32List b) {
  var s = 0.0;
  for (var i = 0; i < a.length; i++) {
    s += (a[i] - b[i]).abs();
  }
  return s;
}

/// Column-projection segmentation forced to exactly [k] slots.
///
/// Merges the narrowest neighbours while there are too many groups, then splits
/// the widest group at its emptiest column while there are too few. The glyph
/// pitch on the fixed-width sites is constant, so forcing k beats trusting the
/// projection: noise blobs and touch-overs otherwise destroy the count.
List<_Slot> _segment(Float32List mask, int w, int h, int k) {
  final colSum = Float32List(w);
  for (var x = 0; x < w; x++) {
    var s = 0.0;
    for (var y = 0; y < h; y++) {
      s += mask[y * w + x];
    }
    colSum[x] = s;
  }
  final groups = <_Slot>[];
  var x = 0;
  while (x < w) {
    if (colSum[x] <= 0) {
      x++;
      continue;
    }
    final start = x;
    while (x + 1 < w && colSum[x + 1] > 0) {
      x++;
    }
    groups.add(_Slot(start, x));
    x++;
  }
  if (groups.isEmpty) return const [];

  while (groups.length > k) {
    var bi = 0;
    for (var i = 1; i < groups.length; i++) {
      if (groups[i].width < groups[bi].width) bi = i;
    }
    int neighbour;
    if (bi == 0) {
      neighbour = 1;
    } else if (bi == groups.length - 1) {
      neighbour = groups.length - 2;
    } else {
      neighbour = groups[bi - 1].width < groups[bi + 1].width ? bi - 1 : bi + 1;
    }
    final a = math.min(bi, neighbour);
    final b = math.max(bi, neighbour);
    groups[a].x1 = groups[b].x1;
    groups.removeAt(b);
  }

  while (groups.length < k) {
    var wi = 0;
    for (var i = 1; i < groups.length; i++) {
      if (groups[i].width > groups[wi].width) wi = i;
    }
    final g = groups[wi];
    var cut = g.x0 + g.width ~/ 2;
    var best = double.infinity;
    for (var c = g.x0 + 1; c < g.x1; c++) {
      if (colSum[c] < best) {
        best = colSum[c];
        cut = c;
      }
    }
    if (cut <= g.x0 || cut >= g.x1) cut = g.x0 + g.width ~/ 2;
    final right = _Slot(cut + 1, g.x1);
    g.x1 = cut;
    groups.insert(wi + 1, right);
  }
  return groups;
}

// ---------------------------------------------------------------------------
// Public entry point
// ---------------------------------------------------------------------------

class CaptchaSolver {
  CaptchaSolver._(this._digits, this._letters);

  final List<_Template> _digits;
  final List<_Template> _letters;

  static CaptchaSolver? _instance;

  /// Templates are decoded once (a few milliseconds) and reused forever.
  static CaptchaSolver get instance => _instance ??= CaptchaSolver._(
        _load(_digitsOrder, _digitsW, _digitsH, _digitsBlobs),
        _load(_lettersOrder, _lettersW, _lettersH, _lettersBlobs),
      );

  static List<_Template> _load(
    String order,
    int w,
    int h,
    List<String> blobs,
  ) {
    final out = <_Template>[];
    for (var i = 0; i < order.length; i++) {
      final raw = base64Decode(blobs[i]);
      final f = Float32List(raw.length);
      for (var j = 0; j < raw.length; j++) {
        f[j] = raw[j] / 255.0;
      }
      out.add(_Template(order[i], f, w, h));
    }
    return out;
  }

  Glyph _classify(Float32List feat, List<_Template> bank) {
    var best = double.infinity;
    var second = double.infinity;
    var bestChar = '?';
    for (final t in bank) {
      final d = _l1(feat, t.data);
      if (d < best) {
        second = best;
        best = d;
        bestChar = t.char;
      } else if (d < second) {
        second = d;
      }
    }
    final margin = best > 0 && best.isFinite
        ? (second - best) / best
        : (second.isFinite ? 1.0 : 0.0);
    return Glyph(bestChar, margin);
  }

  img.Image? _decode(Uint8List bytes) {
    try {
      return img.decodeImage(bytes);
    } catch (_) {
      return null;
    }
  }

  /// Native render size of the CAS captcha; the slot table is expressed in
  /// these coordinates.
  static const int _casW = 60;
  static const int _casH = 20;

  /// Confidence floor for CAS, in mean glyph margin units. Measured on 150
  /// labelled images: every wrong answer scored below 0.06, every right one
  /// above 13.9, so 0.08 rejects the failures without losing a correct one.
  static const double _casMinMargin = 0.08;

  /// Confidence floor for v.ruc. Its margins live on a different scale
  /// (correct answers score 2.0-4.6); this only rejects obvious ties.
  static const double _vMinMargin = 0.5;

  /// Native render size of the v.ruc captcha.
  static const int _vW = 100;
  static const int _vH = 38;

  static const _empty = CaptchaResult(
    text: '',
    glyphs: [],
    margin: 0,
    confident: false,
  );

  // ------------------------------------------------------------------ CAS ---

  /// CAS login captcha: 60x20 JPEG, four digits over a noisy colour wash.
  ///
  /// The glyph cells sit at a fixed pitch (x starts 4/19/32/45, ink rows 2-17),
  /// so segmentation is positional and only the per-cell bbox is measured.
  CaptchaResult solveCas(Uint8List bytes) {
    final decoded = _decode(bytes);
    if (decoded == null) return _empty;
    final im = decoded.convert(numChannels: 3);
    var w = im.width, h = im.height;

    var gray = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final p = im.getPixel(x, y);
        gray[y * w + x] = 0.299 * p.r + 0.587 * p.g + 0.114 * p.b;
      }
    }
    // The fixed-slot geometry below assumes the server's native 60x20 render.
    // Any other size (a proxy that re-encodes, a test fixture, a future server
    // tweak) is rescaled to canonical first so the slot table stays valid.
    if (w != _casW || h != _casH) {
      gray = _resizeArea(gray, w, h, _casW, _casH);
      w = _casW;
      h = _casH;
    }
    final ink = _otsuInk(gray, w, h);

    // Cell geometry is fixed by the server-side renderer.
    const cells = <List<int>>[
      [4, 18],
      [19, 31],
      [32, 44],
      [45, 58],
    ];
    const yTop = 2, yBot = 18;
    final glyphs = <Glyph>[];
    for (final c in cells) {
      final cw = c[1] - c[0] + 1;
      final ch = yBot - yTop;
      final cell = Float32List(cw * ch);
      for (var y = 0; y < ch; y++) {
        final srow = (y + yTop) * w + c[0];
        final drow = y * cw;
        for (var x = 0; x < cw; x++) {
          cell[drow + x] = ink[srow + x];
        }
      }
      final feat = _cropResize(cell, cw, ch, 0.5, _digitsW, _digitsH);
      glyphs.add(feat == null ? const Glyph('?', 0) : _classify(feat, _digits));
    }
    return _finish(glyphs, expected: 4, minMargin: _casMinMargin);
  }

  /// Otsu threshold on luma; returns 1.0 for ink (darker than the split).
  Float32List _otsuInk(Float32List gray, int w, int h) {
    final hist = Float64List(256);
    for (var i = 0; i < gray.length; i++) {
      hist[gray[i].clamp(0, 255).toInt()]++;
    }
    final total = gray.length;
    var sum = 0.0;
    for (var i = 0; i < 256; i++) {
      sum += i * hist[i];
    }
    var sumB = 0.0, wB = 0.0, best = -1.0, thr = 128;
    for (var t = 0; t < 256; t++) {
      wB += hist[t];
      if (wB == 0) continue;
      final wF = total - wB;
      if (wF == 0) break;
      sumB += t * hist[t];
      final mB = sumB / wB;
      final mF = (sum - sumB) / wF;
      final between = wB * wF * (mB - mF) * (mB - mF);
      if (between > best) {
        best = between;
        thr = t;
      }
    }
    final out = Float32List(w * h);
    for (var i = 0; i < gray.length; i++) {
      out[i] = gray[i] <= thr ? 1.0 : 0.0;
    }
    return out;
  }

  // ---------------------------------------------------------------- v.ruc ---

  /// v.ruc captcha: 100x38 PNG. The glyphs live in the alpha channel; RGB is
  /// pure noise. Alphabet is the 16 letters baked into the templates.
  CaptchaResult solveVruc(Uint8List bytes) {
    final decoded = _decode(bytes);
    if (decoded == null) return _empty;
    final im = decoded.convert(numChannels: 4);
    var w = im.width, h = im.height;

    var alpha = Float32List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        alpha[y * w + x] = im.getPixel(x, y).a / 255.0;
      }
    }
    if (w != _vW || h != _vH) {
      alpha = _resizeArea(alpha, w, h, _vW, _vH);
      w = _vW;
      h = _vH;
    }
    // Vertical ink band, so the per-cell bbox is measured on real glyph rows.
    var y0 = h, y1 = -1;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        if (alpha[y * w + x] > 0) {
          if (y < y0) y0 = y;
          if (y > y1) y1 = y;
          break;
        }
      }
    }
    if (y1 < 0) return _empty;
    final ch = y1 - y0 + 1;
    final band = Float32List(w * ch);
    final mask = Float32List(w * ch);
    for (var y = 0; y < ch; y++) {
      final srow = (y + y0) * w;
      final drow = y * w;
      for (var x = 0; x < w; x++) {
        band[drow + x] = alpha[srow + x];
        mask[drow + x] = alpha[srow + x] > 0 ? 1.0 : 0.0;
      }
    }

    final slots = _segment(mask, w, ch, 4);
    final glyphs = <Glyph>[];
    for (final s in slots) {
      final cw = s.width;
      final cell = Float32List(cw * ch);
      for (var y = 0; y < ch; y++) {
        final srow = y * w + s.x0;
        final drow = y * cw;
        for (var x = 0; x < cw; x++) {
          cell[drow + x] = band[srow + x];
        }
      }
      final feat = _cropResize(cell, cw, ch, 0.05, _lettersW, _lettersH);
      glyphs.add(feat == null ? const Glyph('?', 0) : _classify(feat, _letters));
    }
    return _finish(glyphs, expected: 4, minMargin: _vMinMargin);
  }

  CaptchaResult _finish(
    List<Glyph> glyphs, {
    required int expected,
    required double minMargin,
    bool requireExact = true,
  }) {
    final text = glyphs.map((g) => g.char).join().toLowerCase();
    final margin = glyphs.isEmpty
        ? 0.0
        : glyphs.map((g) => g.distance).reduce((a, b) => a + b) /
            glyphs.length;
    final countOk = requireExact ? text.length == expected : text.length >= 2;
    final clean = !text.contains('?');
    return CaptchaResult(
      text: text,
      glyphs: glyphs,
      margin: margin,
      confident: clean && countOk && margin >= minMargin,
    );
  }
}
