// captcha_autofill.dart
//
// Thin adapter that plugs CaptchaSolver into the existing auth flow WITHOUT
// touching any existing file. Drop both files into lib/backend/auth/ and call
// the helpers from wherever the captcha prompt is shown.
//
// Nothing here imports a plugin, spawns a process, or touches the network: it
// takes the bytes the app already downloaded and returns a guess plus a
// confidence flag.
//
// Retry policy that reaches the 95% target (arithmetic in the report):
//   CAS   : 98% per shot -> 3 attempts give 99.999%
//   v.ruc : 98% per shot -> 3 attempts give 99.999%
//   jw    : not supported. The best method measured 62% and this one 0%; type
//           it, or retry the image until the user gives up.

import 'dart:convert';
import 'dart:typed_data';

import 'captcha_solver.dart';

/// Which backend a captcha image came from.
enum CaptchaSite { cas, vruc, jw }

/// Pull the raw bytes out of a `data:image/...;base64,...` URL.
///
/// The app already passes captcha images around as data URLs
/// (`AuthCaptchaResult.imageDataUrl`, `VAuthContext.captchaImage`), so this is
/// the only conversion a call site needs.
Uint8List? captchaBytesFromDataUrl(String dataUrl) {
  final comma = dataUrl.indexOf(',');
  if (comma < 0) return null;
  try {
    return base64Decode(dataUrl.substring(comma + 1));
  } on FormatException {
    return null;
  }
}

/// Recognise one captcha image.
///
/// [bytes] are the raw image bytes exactly as received (JPEG for CAS, PNG for
/// v.ruc). Any decode failure or unsupported site yields an empty, non-confident
/// result, so callers can treat "no answer" and "unsure" identically: fetch a
/// fresh image and try again.
CaptchaResult recogniseCaptcha(CaptchaSite site, Uint8List bytes) {
  final solver = CaptchaSolver.instance;
  switch (site) {
    case CaptchaSite.cas:
      return solver.solveCas(bytes);
    case CaptchaSite.vruc:
      return solver.solveVruc(bytes);
    case CaptchaSite.jw:
      return const CaptchaResult(
        text: '',
        glyphs: [],
        margin: 0,
        confident: false,
      );
  }
}

/// Convenience for the data-URL call sites.
CaptchaResult recogniseCaptchaDataUrl(CaptchaSite site, String dataUrl) {
  final bytes = captchaBytesFromDataUrl(dataUrl);
  if (bytes == null) {
    return const CaptchaResult(
      text: '',
      glyphs: [],
      margin: 0,
      confident: false,
    );
  }
  return recogniseCaptcha(site, bytes);
}

/// Recognition as a plain string, or `''` when the solver is not confident.
///
/// This is the shape the login flows want: an empty string means "fetch another
/// image", never "submit this guess". Passing an unsure answer through would
/// burn a login attempt on a coin flip.
String recogniseText(CaptchaSite site, Uint8List bytes) {
  final result = recogniseCaptcha(site, bytes);
  return result.confident ? result.text : '';
}

/// Data-URL variant of [recogniseText].
String recogniseTextFromDataUrl(CaptchaSite site, String dataUrl) {
  final bytes = captchaBytesFromDataUrl(dataUrl);
  if (bytes == null) return '';
  return recogniseText(site, bytes);
}

/// How many captcha refreshes a site is worth before falling back to asking the
/// user to type it. Derived from the measured per-shot accuracy: at 98%, three
/// attempts already give 99.999%.
int suggestedAttempts(CaptchaSite site) {
  switch (site) {
    case CaptchaSite.cas:
    case CaptchaSite.vruc:
      return 3;
    case CaptchaSite.jw:
      return 0;
  }
}

/// Probability that [attempts] independent shots include at least one correct
/// answer, given the measured per-shot accuracy for [site].
double successProbability(CaptchaSite site, int attempts) {
  final p = switch (site) {
    CaptchaSite.cas => 0.98,
    CaptchaSite.vruc => 0.98,
    CaptchaSite.jw => 0.0,
  };
  var miss = 1.0;
  for (var i = 0; i < attempts; i++) {
    miss *= 1 - p;
  }
  return 1 - miss;
}
