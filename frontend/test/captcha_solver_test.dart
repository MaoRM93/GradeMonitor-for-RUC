// Regression tests for the offline CAPTCHA recogniser.
//
// The fixtures are real images captured from the two login backends and then
// labelled by hand, so this test needs no network and no extra assets: the
// bytes are inlined as base64.
//
// Run with:  flutter test test/captcha_solver_test.dart

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/auth/captcha_autofill.dart';
import 'package:grademonitor/backend/auth/captcha_solver.dart';

void main() {
  final solver = CaptchaSolver.instance;

  group('CAS (4 digits, 60x20 JPEG)', () {
    test('s001 -> 6978', () {
      final r = solver.solveCas(base64Decode(_cass001));
      expect(r.text, '6978');
      expect(r.confident, isTrue);
    });
    test('s002 -> 8650', () {
      final r = solver.solveCas(base64Decode(_cass002));
      expect(r.text, '8650');
      expect(r.confident, isTrue);
    });
    test('s003 -> 7463', () {
      final r = solver.solveCas(base64Decode(_cass003));
      expect(r.text, '7463');
      expect(r.confident, isTrue);
    });
    test('s004 -> 7854', () {
      final r = solver.solveCas(base64Decode(_cass004));
      expect(r.text, '7854');
      expect(r.confident, isTrue);
    });
    test('s005 -> 7781', () {
      final r = solver.solveCas(base64Decode(_cass005));
      expect(r.text, '7781');
      expect(r.confident, isTrue);
    });
    test('s006 -> 9972', () {
      final r = solver.solveCas(base64Decode(_cass006));
      expect(r.text, '9972');
      expect(r.confident, isTrue);
    });
    test('g001 -> 2634', () {
      final r = solver.solveCas(base64Decode(_casg001));
      expect(r.text, '2634');
      expect(r.confident, isTrue);
    });
    test('g002 -> 4338', () {
      final r = solver.solveCas(base64Decode(_casg002));
      expect(r.text, '4338');
      expect(r.confident, isTrue);
    });
    test('g003 -> 5692', () {
      final r = solver.solveCas(base64Decode(_casg003));
      expect(r.text, '5692');
      expect(r.confident, isTrue);
    });
    test('g004 -> 9939', () {
      final r = solver.solveCas(base64Decode(_casg004));
      expect(r.text, '9939');
      expect(r.confident, isTrue);
    });
  });

  group('v.ruc (4 of 16 lowercase letters, 100x38 PNG)', () {
    test('v001 -> bxfp', () {
      final r = solver.solveVruc(base64Decode(_vv001));
      expect(r.text, 'bxfp');
      expect(r.confident, isTrue);
    });
    test('v002 -> kuqt', () {
      final r = solver.solveVruc(base64Decode(_vv002));
      expect(r.text, 'kuqt');
      expect(r.confident, isTrue);
    });
    test('v003 -> ufyw', () {
      final r = solver.solveVruc(base64Decode(_vv003));
      expect(r.text, 'ufyw');
      expect(r.confident, isTrue);
    });
    test('v004 -> vyah', () {
      final r = solver.solveVruc(base64Decode(_vv004));
      expect(r.text, 'vyah');
      expect(r.confident, isTrue);
    });
    test('g001 -> vkux', () {
      final r = solver.solveVruc(base64Decode(_vg001));
      expect(r.text, 'vkux');
      expect(r.confident, isTrue);
    });
    test('g002 -> aapw', () {
      final r = solver.solveVruc(base64Decode(_vg002));
      expect(r.text, 'aapw');
      expect(r.confident, isTrue);
    });
    test('g003 -> gyfn', () {
      final r = solver.solveVruc(base64Decode(_vg003));
      expect(r.text, 'gyfn');
      expect(r.confident, isTrue);
    });
    test('g004 -> hbdt', () {
      final r = solver.solveVruc(base64Decode(_vg004));
      expect(r.text, 'hbdt');
      expect(r.confident, isTrue);
    });
  });

  test('garbage input is reported as not confident, never throws', () {
    final r = solver.solveCas(Uint8List.fromList(<int>[1, 2, 3, 4]));
    expect(r.text, '');
    expect(r.confident, isFalse);
  });

  test('a data URL decodes and solves', () {
    final r = recogniseCaptchaDataUrl(
      CaptchaSite.cas,
      'data:image/jpeg;base64,$_cass001',
    );
    expect(r.text, '6978');
  });

  test('the retry budget reaches the 95% target', () {
    expect(suggestedAttempts(CaptchaSite.cas), 3);
    expect(suggestedAttempts(CaptchaSite.vruc), 3);
    expect(successProbability(CaptchaSite.cas, 3), greaterThan(0.999));
    expect(successProbability(CaptchaSite.vruc, 3), greaterThan(0.999));
  });

  test('jw is not auto-filled', () {
    expect(suggestedAttempts(CaptchaSite.jw), 0);
    final r = recogniseCaptcha(
      CaptchaSite.jw,
      Uint8List.fromList(<int>[0xff, 0xd8, 0xff]),
    );
    expect(r.text, '');
    expect(r.confident, isFalse);
  });
}

const String _cass001 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD1W4vY'
    '7e1uZ5CFFshkk4JwoBPb2Fc5YeINc1Blvo7K0i0x5AqRyswnZOPnH8PfdjjIGB1BOlqUEl/pl7bo'
    'dsk8Twg5/iwyjdgH1GR6DIz0rzYf2cLKyGm/bf8AhIlKoVbduVhwQ2flCgAjHYYz3rGtNxku39f1'
    'Y6pTZ3XiLV76xfTrLT44Zr+8kYQvN8qxhOXLHdzgdu/PXABZo+vanJqz6ZrVtAt2iC5hNqGxJGcq'
    'SAfQ8c4+neoPFkemtZ2z6utzEI5B/pUIO+BuzggEgHaAeCD8vfBGJ4YtvN16fWLZbqSx8kwLd3Uh'
    'Mt0+/O/2AC7R/ujvux020MpTalozd1jXvEOlR3Fx5Wmm2jb5A6v5m0tgbhkDPIzWtq2tTaPoLXtz'
    'ErTRohYRco7kgYBPQEnvzjPHSsXXAup61pWmFzLGXN1KGRmIVc4HPGGOV78gfQ2fES3U3hi6Wyi/'
    '0jywP3acshOGHcElc+h7Dmh7Cc5JSaZUXxJrUE+nNqcWnvb37eSi2TkuGO3GQxIYcjlcjnryM9Gj'
    'XzD9yAFHGMg4/Pp9OPpXndl/ZJ1LR38Nxz/bY2zc5BYeVjDlw3AOCR8vHX2r0eGJZY94jkbPXHlt'
    'j25/lUomhOU73d/67j5reMG5OD9zf178/wCH+eKyw2ABtU85Oe/tRRVI2qLUtAebpjOxJaNgF+nH'
    'H6mpWt0kZ8lgdwBI4zlyOfyz/kUUUC6fIoFyQw45OeOP0/Gp4ywt5JN7biGHX3XP86KKCELeYjvH'
    'EaqgAxwPUf8A16ZJc+a5eSKNmP1H8jRRSL+00f/Z';

const String _cass002 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD0e9vo'
    'rHTbm+cM8VvE0rhMFiFGTjOOcCuAbxrr0GnWuvXtvpv9kTTAeTBKfPVTkDBJ2lhjkDnrwvO3ttVN'
    '0lheLYD/AE0wubfGM79p29ePvevFePxWuif2Vp0Gjw3n/CWpMgERRgyyqxLbw3ybRjjHIwN3RqNx'
    'zkz1HXdak0pYre2gkub+6YpbREkBiOrMcgBQCCen4ckTaVd6188eqwWhbgxyWrMVYHOQQecjAP4j'
    '3rB8ZW0DXGk314832GCR4rvZkMocAc452HGD3wcDk1D4YNr/AG9ff2EJv7D8oE+Z9zz8j7m/5vu9'
    'ffrxtqL6mfO1UsNv/Feuv4ov9J0+60G3W1aFYhfyOsk5dQcKAfmOfbuK63UdVisdNnurmNWWNCwA'
    'P3j0A74ySB7Zrz7xXqXhS7TV7STT2k16dzHHH9lbzzLwkZVv7pwrAA8g9CSQeovLPULnwGlnKsj3'
    'sdnCJgzbmLpgsDjO4kqeabbtoatuzsSw6vrVje2i6xFZrBcsIsxM26NyMqD1znpxn61vSzBGGU6j'
    'OVc81yNxqtt4guNNtdPLu8dyt1JmMjy1Uc7j6nIHcZ710rgjAOelSpCjLexYndlKsDySR+R4pWUG'
    '5A7Fj/IUUVRYMilASODGSB2B4PFRMm24EQJ25A9+f/10UUmJkOeMVciB4IYgsQD05+XNFFCEiJVG'
    '+ZSM7VOCevFRCRwAA5AHoaKKAZ//2Q==';

const String _cass003 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD067aa'
    'Nz5EirLIhEXm58vf2Bx2PHT09zXNHVNfttUgs7xdOAu3feAGGAqqSMnjO3gdeTzXTOfMhuoiryBD'
    'kfLk+uOcZwe3piuWt2F/4rurtIlSG2jFumUwAw5cc9wSwOMcNk8ZJ6ArXurPd/8ADmpNdSW1r9pZ'
    'yLaDJMsZLFBjJHuOAcH2Gc1m6Rq8uoXd9FcwWcKW3ltGTCVchgSA4z1xgHA4J/ESatBqN9c2wtEt'
    'leOUSlLhny+0fKMoMnack5OcgdcYrG0calF4m1OSSOzcIUE/lFsA7GKlM8445J/DBwawlNqaXT/g'
    'GqXutmrca/qM19Ja6NBaRwwExzXEoYRNIMZ27QDx36j9M6kl9d/ZI3hh8q/njTELP+7R2PJJwQRz'
    'k454wOSa4WeLRoJ9Sh1drtZTO01uEJZdj91HA3cAEng7QO1dVpl5PD4OjfUPNBjCiclQzIN/DYHP'
    'C9e/HrmphNtvmf8AwP8AIxhNtj5dc1fTdUs7XWFsBHcvsR7RmyrHABIY8ryQfTr6Z1nu7+GWSJYh'
    'KFY/MEY9efX3riPL0STUtK/4R8O1ysoE4CuV2dGJLc89sDue+BXYG6gtmaJrNJMHILoFbnnBGO2a'
    'MPNyvd3/AB/E1bG3lzPbXk8aSkq2N24A54HbGKSzmlkMpMrgxRtImDwCBjGOmOfSiityLu4FBAzz'
    'R5Dwsyjtnayjn8GOasm2imtLsspBheQJhjgY56dKKKZSMtJnTA4ZRj5W5HBz/j+Z9aniuJCZ5FJQ'
    'hQSFJG75h179+vX9aKKRCFtrqRriCNtpTIUqRwf4effBx+AqS+ndJUX5G2qVy6BicMw6ke1FFHQd'
    '/dP/2Q==';

const String _cass004 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD1+6ub'
    'pbSRLZIjfEOsayZCb9rFSe+0kDv685FcLNqniyy1zSNPuP7FAv2aRJLbzeEX5jwx4O04HBz09q63'
    'UYpLeQTpGwmMuI3RsjB5xj169sc85PNcRYTS6t431DWNnmRadGtpG5iOA5JLnPGCGLDjH3uvcujF'
    'WbM6LVpcy0S/4C/E6HW9RvLC6tbWCGN7+5kEMUxkKA7cZ3885DL0PfrxiorDU9UTUZ9J1CONrxFE'
    '26B94ZeOCM53Z2nP3gOemKr+KTBOdHl1FLr7CuRdNGvJwBsYEjOMsc//AKiaOgi3XWLhNKlZNOdY'
    'w8rrwZQ3BQkbhgMepHf1ArmvLnsct9S7N4r1z/hIbrS4rjRbcwGNEF8JEaYuoORj/AdRXR3F1tUA'
    'TMse7qriQFh83BPJ7egyMd8ji/EOqeHLmLU7a6sln1qUFA6xP5hlHyRlT0wcK3BAIPQng7BsrtfD'
    'Qt43SK/ayVZDeZDLKAu7DDnOCSME84zVQ3Z11opQi7W/rcgl8UXx1qztYFjFhI7ocxsMyRjcQpP8'
    'IJUfUNjjFbt3q1ws37i7V0Iz8sW0A+nOTXEXdrrNnrejW7jSBIkcscGxnMYUR4JbPP3cEEdT6nNd'
    '4j28CCKe6tpSvCs8HmfL25B/Q/yxVxt2OYsalmaeSElgsds0o2kj5s45/DI/E1ml/s0ZeNQNrRMF'
    'ycZYbz39gPoB3GaKKIbAy49rELWSMgsirO6Bj9wq2Bj29Qaj8mK5jv1eJFNtnYyKFPGeuOD939TR'
    'RRcDMa4dym7kKoQjJwyjoD/n9a2rqJTabyXLbpFJ3n5tqOATzjOFGaKKqejQIoQSvI9izsG/eGHB'
    'Ufcwox054Y1rQ6dbTwgzI0jKzqGZjkgO3XFFFKppsCP/2Q==';

const String _cass005 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD1u8nv'
    'Ft7s2kluZ4gdiyoduSMjJB6c9fY1x0XiLxNYavpunXMWluty20rGsu5Qn3hyeGI6cEZ/Gumvo5Re'
    'XLrIqABHUEjJ/hB9sZPP0rkbIJqni7U72SONVsYBax5TbmTPzkE4AYHcMAcg/ieVRVjSEt7ra/8A'
    'wDoNTvtfUQvprWCIXbebsyMOpI2lBgjBII56DpUfhjXtZ1ZrpdQSxjeC7a2VIFcbiikvncTgcpg9'
    'evFRahef2Rot9eSogMVvvRZAWVyeFJA92UZBGPzpnhHRpdI0nTolQreGNp50ePYV3diO5AOOvYZx'
    'ihpXMVKVyrL4r117rUxp0dkLfT3ZJPtrkuzjOeVIAHBxnAxnnjA04PEtxqeipqNkpV2jZvs7Fc7g'
    'SNoYjB5HX0I44NcbqB0eTXdal8SrcLcySkwYBDeUOF2bRtLYXb83GcZ6NXSaJb3Fn4at31IvbyQ2'
    '7McqAVRd3BA5OFxkfeHTBoha+pnGU27J3HaNq2oy6pf2mowWltLa+X+7jyjHeC2C68EgYGeF7+9b'
    'R1ERnbJDKWxzi4cD8OTkd8+/4niLDW9M/wCEl1CWC6wty1utuQjguwXBPTjn19eMjmuvWyurqNJY'
    '4QVIPIKjPJ7cVvVgk9VY3qqUZWStt+RYvGaW8O5jnypBkYzgF8D9MVQFzIJvOBPmYGGJJIPr/n1o'
    'oqFsYy3Hs7wm3lRyH2ZHt8xH9P1Na1uqxXFowVSbhSxJUZT5einsO2KKKmexVPcZeQiSCOUswkje'
    'RVYHnC7iOev8I/Wo4bKGRtgXbiZ4SRySApOec4PHUYoopLYprUhsrOOayaVid3mqnQdDgdx/tH9K'
    'tadp1tNZJLLGWZiedxHfHb6UUU5tpCppNq5//9k=';

const String _cass006 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD1Geef'
    'Tku75QHSANLMsa4LAO+e/XAPXjHuAaw5dY1yK3h1jUre0TSLl1do0w0kcbEhW5BBIBXtkj0wdvQS'
    'JDDM85iaRZJJIriNk+RkLEckjHpx/wDXrgbqHTb6FtL0mXUJneTdHbzyOIrFchmZlx1GWXqerHrj'
    'PPJtGcEnudD4h1u50y/sLTRZ3nv77IRrtiI41UBizZGWG0nAHPcZOAY9I8R6lNPc6PrItReQxpPB'
    'JaqQnlthd3K5XYw29id/HTJh8WnS59OeXV7WeIJKrR3lqhD2snViW2kgFsA5zyVHoRieEdNin8RX'
    'eqW8ly2nNA1tDfXhLNdPv++cjhcKV9sDuGwm3c2jGLot2/4f1/Qu6v4l8YaDbX2oxrpH2FTlEfzW'
    'faX2gjJwWyeecdfSuouFvJvD8ThUlvpFBJ8xkt1lJ2s+WGNmctjhuw68cl4kEd94t0XSZY0eNLn7'
    'ZeQ+SWConRSPu7WO9ep7euD1etalb6NbTXQmLW6xgOpB3Njam0qMHP1wOTjHWuifwrTUy7aambp2'
    'v6np2uxWmuGGYXEUiQTWUhfDKctkOfQDBAx06846FY9P1FnmnmSFwduEYIG4BLYPPJJ/DFcZoGt6'
    'XqXiaDUbiVZNTmV1jgjR/wByhDfKG2jLnLEt05wNorduvME2JCCcccAED0IHQ+3bpWb0HWXK7NWN'
    'Vp3lnaHhVjvNgIGchy+cg8H8qluYEgv4dwExLRoxlUMWDbhzx1G0YPX1zRRSMjLWMTwxs7N0k43c'
    'DZGCOv6/0rS1Mj+zrS6CKGZVRkAwpUjOPpxx6UUUIEVtMuTcXKWkscbRyJsf5eWCglc+49f/AK1J'
    'EvzxIWZk8yAFWOQdwyeD9AOO3FFFAF3WIUtbeK4jGZgyr5jck4GQT6nj/PGKOqXE0WoSRFlkCAAN'
    'JEhPTPp70UUMUj//2Q==';

const String _casg001 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD0a7DR'
    'QPcW8KTSIrFIVPllj6bu3PGT0ya5wavr2k6jZLrCWUlrcTfZxLa7yUduBkMeRwenofTB27y5+wrL'
    'cyOyLEpLORn5RnJIA54x71x1nrui6xrFrdX0gDo/lWdoI2JQk43s2MFycEDOFAHU8iJyV9NDWCvf'
    'Q6TxDrL6fDHHBbJc314WS2RU+8RwWJ7KBgn69uSJNOl1aWKX+1PsYdFUxvBkq/XK4YZ3DGc8j5hj'
    'vXP+LLeIyabd3TTfYYJXjuDFnhXAA6fwnaQe+Dgc0eFngTWr3+wzMNG+z/PvBMZn4+7u+b7vr39t'
    'tZ87c9Tj537Wz/rQ1ryXWUe4mt4tKit4922K4dt5AzyW4AJxnqMZwe9amj6gupafb3tuzxpLkNFI'
    'd2wgkY+mQcHvxXM61deG7h2TUI5UvIkKHCur4GSMdVOc5BPHIzUsFvqzeEBa27x22ovB5aPPlfKB'
    'PBBXkMExg4yDjNdTsktLE0pt1nFO69b/APDeg+XxLenxZaaZbpENMuXubcvLGyuZIVJbYSQNuSq5'
    '9Vf0BPYwS+dEG79+e9eU3Vv4m0/xF4ZttuhrLElwlkqNM0W0RBW3knPQcY79a9HEaY+eNV64BYdM'
    '/wC8KqT5bWOx6CzkxRQuCSX+Y7jnnA/z/Ko4C0hmJdh8jMcd/r+dFFc8tyRhZvJVtxyWYH36fn1N'
    'PQmNA4PITcPb5sUUVKeoA07okOzC4TtxnkjmokkKdgRzwfcYooqnugLEYX7S6bFwGH4/Njp06Gry'
    '28a527hk54Yj+VFFbQSGf//Z';

const String _casg002 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD0yC7a'
    '3trVPMaSOQDawBLRt02kfxLnOPocdBWLr3i6aO8srW0UG3N1HBdzGIjJbBAjJ/iC8n0JXk1pozLo'
    'YMM6RzhJNgm+6WOQOo+Zem5R6cc9eE1S28RWNjpunXSWTD+0EeNg0ju85LcuT1zuycexHXnJRTZM'
    'EmdvqGoakBby6ZFAjgsbh7lHEcTYwV+Xn5iQfbbzyaj0LxVPd6jcaXqwt4LpU8xJrdvk28cHcSQ3'
    'Pfr+Wcee9sLWxFvrieZFOimQwq+wuuDsyMMATk/8B745z9DWBNZuLrSFuIdLZQrPg4WTP3VY8nCk'
    '9cdT2xWE0vaKKf8AXp+pm3qaur3viKzur28gi0fykdwFllfzVCj72QQAGxkc4UHBI5q2fFcq+GLb'
    'X4beVLeUN+5aXzDvDbcFiOBkfiB0BrnPEFz4TnluF1J5ZLyBDAihZEdQrHlSPkO4HcM5Hzcn1nit'
    '9RPw6hhDFrvYVa2C4dFBP8Pf931OMjgda7pwXs02tfTyM1J8zsy9J4j1T7RpkmsQac9tcsFX7HMf'
    'MG4DqN/Iwe359j1n2jyPla5nAPzL+8j+6eRy/J64yCRx17DzaEaQ11pL6AJ1v4yGuCcgBAPmLFjg'
    'N/u8HPGDgV3ZtzOBILS2CkcbVlYH15Xjrn/9WDXOkrFwbZo/Z47S+tII1BjlR0dWGQcAc/U4GayL'
    'u2ij1Ke2jXbGqlwBychCep560UU4PX5FFazJbUIScAtIOgxgk9QOnH5VutbF9YMTTOQYfMJ2pknJ'
    'Xn5cHgmiirluBTvYBbrchGb5GDJg7QpHl8gLgZ+Y9vSia3jAmBUMArhQR93HmHI9OYwcdOW45ooq'
    'egGdAzTGSJiNhV3wFHBCk8ccdB0p8OoSQRLGiLgdw7rn64YUUVU9gP/Z';

const String _casg003 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD16S4Z'
    '4g8XLKckKd3t0HUdfxA98cl4e8TarqkqTSS6SIZAzSwxbzOm0EA7Se+B3xj0rptViSK1mu/LDmNT'
    'Iybcs+B0GCDk+nc4rgTPos2paQNAh/0mC4SR5IUYbYh94OWxk9PXPPPIFcVR2as/kc8VFrQ6XWte'
    'nsGRIFWa+n/dxRRg7WxzknPTBznr9OTTrW81SUP/AGk0CsoDI9rIcMSCMbTyCO/Yg/nk+KhDLJpV'
    '3M0yWkCtBcGP7wDLjsc7T0PseM1W8PJF/at22l7zpSouXdWMYlyOVyM9Ouf/AImumysdCirbF1tb'
    '8T399fw6Gtp5FjI1vuvAd88q/eC44HVQNx5yDnnA0Y/EV1qPhGK90hA+oTKohjmJ25LbTuOOQvOc'
    'AE7eOtcrra6FZ392jf2pBqMwVTYWTsqX7EcE4Ugq24qSGz97AyedKxVPCngZZ9UH/HlGTKIiH5dz'
    'gDHU/OoznGc9gSHJKwpQjbUW11vxNZ+JLXStbj0+dtSQm1uNPYlQ8XzMrBuRgYOcY5787eh80oSp'
    'up1OScKQw/MNzXC+EtX0HXddW9v7yKbW54jHa26xSYs4gGYqGKgM2NxY98kLxwe/g+0Ykwc4cg8S'
    'Dp7LwKlkqyFt7uW8ujDKR5cqlSoHAwM5HvTdPUMru2SUZFXkjAJwfp1/zzRRSB6RdvIbbxC5FtE7'
    'MF3OOD7A1YkVVNl8pKzKFKliQoOM45yPSiihim9fvKYUi9+zh32eZs69skf1P51amjWC2husCR3A'
    'DCRQQcjPp196KKZciuu0aiYiispkMfzc/LnGPwqHzlP3oI2PqS35daKKRLbP/9k=';

const String _casg004 =
    '/9j/4AAQSkZJRgABAgAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0a'
    'HBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIy'
    'MjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAAUADwDASIA'
    'AhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQA'
    'AAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3'
    'ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWm'
    'p6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEA'
    'AwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSEx'
    'BhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElK'
    'U1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3'
    'uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwD1m8v1'
    'sLSe7lVngiR3ZlxkbQSRg49CB+H1rlP+En16K1t9Xvbaxh0t3UtGjMZkic4Vjnhh06DJ9snHUXVv'
    'A5mik2YlXOGJ2kHhgw9Djv1zXmE9pZ6mn9laMNRnmc5FrNIwiscNlmK47ZZe/wB48k4zlQjGW6/4'
    'Y5kludj4h8V3tjNYaZpdrDLql/KyRPcNiBEXBZmwc9D0HuecAFdD13VG1S90LxFBZJqEca3MBtix'
    'jnhLFTgNyNrDHPJzwDjJzPGEOlyadb3WqC5hht512XtmDvtW5IYMASqkgDocsQevIyfBNgl54qvN'
    'Z01rx9Na1Nml5qUheW7k3D5unACrtH+6O+4CVFclzXkVjb1O98XKL68srPw5b2EDSeWt47eYyp3L'
    'AhBuAyMkYB5PBNXbXxXZXPguLxElrcRgpvEKv919+wgdtu7POOnbPFcb4ovfA99c3g1xbmHVLZXg'
    'EYSVZAAW27R9zkncCxxgjPpW9oFncL4AtbfWLGeSZLdlkhMfzBVJKKAP4tgXjggj1zTnH93e1n/X'
    '3jcdDSi1jXNPms4tdjsPst6PKV4WYtFIVyqt1znpx65z67Pmhwpa+kTjgYJ/l+X4Zrz+1tLS81TT'
    'o9HuLu+W0kjmknuJGEcCA/cAIGCSB+Qx3x3DRoWOJFTvhg3fn0rniRFFq8kZJGK8PCyhX74IJwfW'
    'q8YMwkkd23gYyD1+Vv8ACiiqKjsSkGO2Yh2yVHU+yjH0+b9B6VUSRo2yvcYI9R6UUUDRYB2XToMb'
    'U38Y64yf1wBx2qe4VWkgDDO+Qq3J5AbA/HHGaKKCXuipK5VlGSWCghieRnDfzJ/OpLnZBMYRGrhO'
    'hYnPr2PvRRQDP//Z';

const String _vv001 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAAE4UlEQVR4nOyZb4gUZRzHP3MpmFam'
    'xizXRBFdFuXlhtWrCspbFsxStCjNiv4Rk5A0EL2YsBe1hEVbvdDFpIL+6FH0pii6RkJL6B9XY4NF'
    'RWTZQLOXVFja9WcnnvPZY9r22dvnbr0bcT5w7MzzY37Ps/ud5/fnuS4yUkUmSMrIBEkZmSApIxMk'
    'ZWSCpIxpyZtCbzmWl696gXPt1Czp2CbbISkjEyRlZIKkjEyQlDFNMR5P8jo6TsEodmOwHigCpwEG'
    'sBd406sNrJvq9alQCfLPJK+joxSM4jwM3gfOaDD1ALkpWlZbqAQZ7ltQNgyDW4C1wAVADfga2Ao8'
    '6QXOH5O81vYxuDchxsvA08QMY3AuMXsm6j6fK4kIctCP3Fn5XGk+8KB4D4A5QBXYDpT8yP1Kf+kJ'
    'En3IZmA6cJviuU+BxV7g/NzuRKZlix/mOmBbNaysbmLvB65X2XUodBV9YCEwRIzlxQN/TcRfI1IQ'
    '5Pd5DjhBCCR/z+OlTdwv8SN3p45vVVK/RorxBiAaxMvkj/WetF8IbNH8HjbwI7DKtOylSYNp2cul'
    '/x+AuzX9NqNHfg52WowGRLQQofE8sVv8yJ0JXATsBsT11nyudKKOQ5Ug3cDzXuAs9QJHdO27vMAR'
    'b/gVCVFWFnrLi9qdqBpW9gN3yNvNpmXP5rAYYptvkoXErdWw8ovOF1AwS37+3gFfrRAv2DI/cr+o'
    'D/iROwhcLcI+cCqwRsdhq7L3gcYBL3BEsn8oMXSjzmTVsCJ23DNyoY/L4SfkC7CpGla26/hrRsEo'
    'HjdRHxq84kfuocZBP3L3AW/L26t0HKqS+jde4OxT2HYAIqHPAC7RmUwiEm4fcLtp2T/BSOEgkt99'
    '4/A1SqGrKMLsCiAZDlcWuoqjJbxXGzAmMkcTPmth+0TulIU6DlU7ZK/qAS9wREz+Vt726EzG4V1y'
    'QIQmGaLulyX2TdWw8r83TZNnG8QQ/AnsT/x1ml9b2Ibk5zwdh6odcmCM5+rV1ck6k9WJY3YaxkgJ'
    'LUrGPXEcfzweP0m82sAp9evErnjdqw0cyVPrViG/HjprnXA41taePp7JRp0b3CPF+Fv0OIZh3Dke'
    'PylgbgubKT+1dqZKkJPaXEirLdsU07LPFE2TrNOLMh89alq2pesrBeRb2Or5dbeOQ5UgZ6keKPSW'
    'Zya64C91JpNskTV6qRpW3gEeAWaPdNNHHzfkc6U5jYP5XOkc4Ep5+5qOQ5Ugpxd6y/MVtmIi93yo'
    'M5lp2aLZXAx8HsNjcniDFHaJadlaNXsKEAn7rXyudHF9IJ8rXSpyl8wh38nmsW1aJaUNfQvKjUcr'
    'otRdnxh6sd2JTMvuTvQe9lBYGemgq2FlONGdP2VadqoP/xoQVeL5wEf5XGk4nysdko3z2bIwWu1H'
    '7kEdh6oqKwSWGwY7Cr1l0ch9L8PUukTc3OYFTqAx10ZZlb1QDSvvJg0idJmW/ZJsNDfK45qjAZEf'
    'FgGuPFycK3eFaHAf9iNX2T6oUAmyFlgm+4XLm9g/AO7SmagaVlaMYV+je8yQAmb4kSvC7c2dctgs'
    'ZIkafpcXOCLerxLX8kzoN2AQcIRIXuCM1ascC3S68//vDvECx2i47wf6Oz1phprsf+opIxMkZWSC'
    'pAxVlZXRAj9yO57MM1JKFrJSRiZIysgESRn/BgAA///A20bLbbw/ogAAAABJRU5ErkJggg==';

const String _vv002 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAAD5ElEQVR4nOyaX4gbRRzHP5vYrBUp'
    'FQJSq4sIgoYiFEWQbhGtK0hVulKwRNT6JvhQ+qCp2xUVz5XTF2vxpfogitcnb0VRhCAiHmIFxT/1'
    'UHzRPIjiIrX2xOS8RuZuIrk/m9vszuVGOx/Ym52dy29+yfd+8/vNXEoYtMIIohlGEM0wgmiGEUQz'
    'jCCacV5/x478rrx9ox3Ee9fHpXMbEyGaYQTRDCOIZhhBNMMIkoOGW3+u4dYfXAvbRpAhabj1CrBv'
    'aYWqiqGM2pH/OlCX3QPtIH5hmNeXa2GvrH5sbnpsLOV3QuApcT83PWYNY39EnAQuBY423PpR4Pfx'
    'qYnNqoxnjhA78g/1ifHisGL8j7hGtgeBjcDFKo1nihA78ncDT8vue104oNIJlXhOIpaUh4H9wOXA'
    'b8AkcBh4Hri32armjrzxqYm/Gu783+Xf4l6p8wMEOdu7sSP/KmBCRtPJLtzdCeI51Y4o5DhwF/Aj'
    '8BIgPvxbgRvX27EspAlyRvyoRP5FwFvAJuAXYHcniE+P1sXseE5ypxTja+CGZqs6I5/bwLvAzevt'
    '42qk5ZDTlcgvWSCS+JWACM097SBujdi/Yblftk/2xBA0W9U28Pj6uZWdNEFOWSCqoNtkf387iD8Z'
    'oV95uV62H64wdqJ/KS7IrFjNFdlaRJogIrQf7etvXIvJUyhS6oqKZ67ZqiZLB5qtqvgQ/yjm2r98'
    'A9zTcOs7Gm79FkU250kTZKeoIoCfZP+IHfmOyokHcGHB1w8qOGYL2u7xEHA+8AHwsiKb86QldZHA'
    '9wJ/ylAXSf2VSrRnVyd4s6tg3vKAsa0F7P4KXOI5yeZmq3qqf8C7LBHvVckGbnxq4mOgpsLWUtIi'
    'ZKodxOL6HHhGPrvJwjpYcL4zst2yojNXH7ZkdOblU9nuWDZice1aHXeoZNWdenfhGONL2Y3syN9W'
    'YL7vZHt7qRYuS4qWZd0HFFkaX5PtE56TXNB76DnJBlF5FbA7MlYVpBPEs7Kc7FUWr1Yif0PO+SZl'
    'u9WCd8q10C3Vwi3lWritXAuF8MeAZQk5K81WdVLOcR3wreckx8Ql7uWu/Ye8tkdFprOsdhCLCOkd'
    'Bm63ctb0XTgCfCW7u4CPrIXCQWzkQuAL4IE8tvvYBzRkRSUi7g7gfcD9LyxZmR3sQmSB2AmLtfiQ'
    'Hflvt4P4xDCTnZ0emynVwp0WPMKCrStkghdL2XEp2KYida8sb5+V1yLk0qU1i977at86kfnjM6AC'
    'fN+F7Z0gnhmZtwXxnORnsVcpcrhoUIgQxHMSFWX7mmH+Y6gZRhCDYRAmQjTDCKIZRhDNMIJohhFE'
    'M/4JAAD//zC57lpDAJbwAAAAAElFTkSuQmCC';

const String _vv003 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAAEA0lEQVR4nOyaW4gcRRSGv4m6ZnTR'
    'EMOIN1YRnOAMwVvUjnGCotDqUwKD6EjwRVR8ErwwERFBbfVBX3wSExWZB2+gSLTFTYyd1RYhIqYH'
    'mfVB8YqXkIBE4y5uy9mcXoZ2Ezuzvd21Q38wdFFnt051/VWn6tTMMgqMohDEMApBDKMQxDAKQQyj'
    'EMQwCkEM4/g8nI60utcDW4BLgVHgN+C9qU7t9jz6YxKZCzLS6m6QwQeOA2aAA8CqrPthKnmErAdU'
    'jM9DqEx1aitDOCWE+3Poi3HkEbKu1OfW6U5tnxSmO7WDwMEc+mIceayQFfr8OQffxpOpICe0usv6'
    'fIZZ+l4qlLJyNNLqyt5xF3DefPapTi2zvphMlnvIJcBnfYJMAD9m6H9JkPmsHGl1o1C1capTeytr'
    '/6ZTZOqGkUumvhhU241VGgK39xxv0zx2WY03AGf1HO/3QXz4dftc4BtgrxW4a2K2Z4B7Jem1AvfG'
    'mO1T4ApgzArc747mY26FlJuVsNys/CeESJ3YBnmBLNFBfhu4qdpurOy3VduN0wAZpHcGFUOwAvdb'
    'FaTm1+0VMfN1cjYB1vk1e25c/bo9qldEX/+fGAxhyHpBting1lj9LXLqBral4GNcx21dVOHX7dOB'
    'OvAmcCql2XLEeo1E40kaHypBwjD8AJBZHL+k3Az8FML7KbiJBnZ9X901ekB6bh5bI/Z/R2WoBJl8'
    'creE1hclRFTbjdlZWm03VgNrgVcmHe+fFNzs0KS20Vd3LbDfCtxPgO9jtoZeou5M0vhQCaJs0wGI'
    'VsnmvvoFYwXuPuALEdmv28u1WvaP3VqeiATx6/ZJOhn2WIF7IEn7SQQ5ceDe50DP8X7Q6/2bL2hf'
    'Le93G/Bxz/EmU3SzU/eqy/26PabJ7odqE0HO8Ov2+WLXv0sUrogJMnOEwR9beP8z53ng7BKlO4Fz'
    'gJdSbj8KP5cBG7S8S58T+ryqb+MfSJBfgDXLm5WRqKLcrIjD1Qvqeg6EsF02ceAhvdZ/NWUXHwHT'
    'Koh89hPypToP9Eu3tXrc/UtWaNKG+wV5DTizBDvKzcp95WbFAd4Fuim/zKKjm/fLkgQCb/Qc7480'
    '27cCV0SWZE+Sw4sAz+q6M7O2w08fuFiPwhNW4P6dtO25TD2ELaXDIWsj8ATwFXCHHFSAp9J6mQxv'
    'daOLy1Q283kY1xV4CHgkZpOw9SBwMrD1WBqdE+TQ67/+CdytnzhPD9zt/NgkOUnP8bxFal8EeVQ3'
    '7V0xmwjyuJYTHXcjhvI7iGq7cSGwF3is53jx2Ws0w3S5OKohVmbsPfrTomfz7texMjSCAJKkPaxx'
    'e4+E3p7jJUrGCgqOyDBenSxpCkEMoxDEMApBDKMQxDD+DQAA//9hI/gs8mqBQwAAAABJRU5ErkJg'
    'gg==';

const String _vv004 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAAEFUlEQVR4nOyYW4jcVBjHf1NXpSOK'
    'lzqoSKWKaMUlXnCKI9RLRUo1WLwheEGxD4IGFF3IBForlsnAiC8jVOoFRCi63tqOFS/Vl0KUBR+m'
    'K/pUK3gr2VW8ddbV2sjZfsF0OkvdJINnp+cHIXNODt+XzD/fJWcBBq0wgmiGEUQzjCCaYQTRDCOI'
    'ZhhBNMMIohlGkBSUG8NRuTG8pR+2jSCaYQTRDCOIZhhBNGPo/76BvKkW61cDDwDXAGcBfwFfAhv9'
    'jvt8jq7+LDeGVwMbgAuAH4DXgHVjI+NTaY0OYoQ8BdwOfA48K3/S+cCmarG+Jkc/lwDPAW8DI8Ae'
    '4HGglsXowEUIcD/wo99xf44nqsX6ZuB9wAFeyMnPecBlYyPjbQ62whuBr4FbgUfTGh2qNEtnAN9J'
    'tKwNnHDDbIsrzdJ64Algf+CEx6Z12k/8jru7ey6K+LBQ4HeJlLwYj8VQjI2MT5cbw2p8fRajCwIn'
    '3AvslPEtR1h/h5w/mosT27MW2Z41bXvWwz2uPSjXFs3F5lyoT7kR8AuwMEez3/aY+wM4JovROGW9'
    'CqhieGmlWTo3cMKvuhdWmqWLgKWJ9f+ZVq09aXvWVuA+yetJ1FxLrUn9FAmqxfoS4CF1y8Bi4ETg'
    'hKx/VA/252xvhriov5FwcNssa+PoUG/BWyl8bQIutz3r4njC9qwLgWXASynsHYZ0WKqYPwacDXwG'
    'vC4vQScPH/1mRpDACScTaehIgmwPnPDXuTqKokjZ3y0REaN+fy8FNw+eAYpKmyjiHL/j3ux33DV+'
    'x31kXgkixGnoikqztDi5KEu6innH3xVJJNxte9aQ7VkqhdwDvNyqtf9O/QSHMgwcIKIhdWOGarF+'
    'OnBqTj76SlIQ1U9Py+/u4h5Hx28qQjL4U4KcBqwEbpAPt1zSlfDTzDMV/u2mqgvrQxI58+Kbq5Ac'
    'VJqlbSq1q64rcMLlifkvJEJeCZzw3iwObc9S9Ue1oOoNXtKqtZdnsZekWqz7gAtMAFtlegWwT45l'
    'fsct5OWvH3S/NaNyvqrSLJ3JQTGWJtLV5hx8qg+z64Abc44OJfFa4ElgSurTTcDHwLXAB7n66hPd'
    'X+pb5GFUv74KeBFYLdcmIdqR3WX0HhRUR3ecdEC54U+5yu56ObpZJ4fWHBIhgROqVPKuDFfKeZWc'
    '3wycicy9d6u26wCgurTRVq29L6u9QaNXoYu7qBWVZkkV4CtlnEe6UjWkLN1QXntKA0WvzcXt0k2d'
    'Iptkqj39JiLamdaJ7VnHy+7oycDTKq+3au1Ps936YHJYhAROqGrINhk6ch79xJmIMvhR4u6Q1noP'
    'cGcGWwPNbNvvKm3dBZyUGKemVWvvlT0lg2F+MS++Xo8mjCCaYQTRDCOIZhhBNMMIohn/BAAA//9r'
    'xQ9WJB2J6wAAAABJRU5ErkJggg==';

const String _vg001 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAAENUlEQVR4nOyZXWgcVRvHf29eS23T'
    'BkWROkrQ6iiN6wQvqohFREMv4sWKjYIiiIJU8GPQriNWiVGx6jgi04ofF4oXIlK/MkqC2qmgEYXe'
    'lGzjB6xeiDpRWimuYiu2HZn22TJuNm1ndrI9kfO7OeeZc/if7P5znnnO2S40SqENUQxtiGJoQxRD'
    'G6IY2hDF0IYohjZEMbQhiqENUQxtiGJoQxRDG6IYHTXEC0uxF5bu7OSa8w29QxTjhOP9B8wF/eM9'
    'sXSXTg7W/2gaWwL8nvQnB+v/y6ptG84oUJZwjR+577SYMwS8KeHbfuQOHat+lxWYy6zA3G8FZmwF'
    '5kNHmmwF5ojM+zvrB/kPcQdQl75nG87C9KBtOIuAZyTcLfOPma5qufYzMCHxtUeZf720W7MsMhte'
    'WOrzwtJOLyxtKkKvE/iR+xPwgIRnA+uaptwH9Eq/4kfuL1n0G++QN6S9yArM5a0mWoHZB6xomp8b'
    'LyydA4TABxDf3a5eJ4nj+AXgMwnX24ZjcGh3nAncL8+3+pH7SlbthiFvAfukP1u+a+yOvcCMvJmB'
    'vV5YSj7AFmA7cEtl4Mu4Db2Os3H66eTvvQ34C+gGnpQhF1gM7AHW5tE+aEi1XNuVSkNHM2SsWq7V'
    '8ywm/B/4CEi28lBlYGpfG1rHDT9yvwE2SHiTbTgOcIPEI37kfpdHN132NtLQSiswe9OTCk5XyX/T'
    '+cApYs585glgCkiqtafk2Xbiwy/1zKQNeVe2IC1e7o3dkZSLY3kXE94HzgV6gBfb1MrD4qKE/MhN'
    'qs3bmx6v9afd/Xk1DxtSLdd+k1TCEQwZrZZre/IuJmyrDEx9D9yYbHEvLN3apl4rDki7sMXYWQWv'
    'dUlTvLIdseaT+mZpL7MC83QOpasVqXT1ejuLpakMTH0MPAZs8sLSBUXpCr9Ke16LsauLWsQ2nDOA'
    'RyTcLe3jtuGcllez2ZBRqRCS54Py7Bppd0mZWiDxo8AXyanWC0vdBQp/Lu1w//jSRY2H/eM9lwP3'
    'FrjOs8ASOSiukpR+UlLV5xWccXVgBWZSAq9JSuFquXadFZgTsthL1XKtOV8qSf94z8VyTlgA7JQX'
    '76nAhcBrwACwLM/VSQPbcFYDH0r4oB+5G2zDGU7tmCv8yP0kq26ry8VGFXWVFZhJJXSpxIWlq7lm'
    'crC+Tb70LXJft0rMWRcT3wx83Y6+XJc8J+GPslOQnTEt/edtw1mQVbvV5eKYbL2TgXukNP0hJp7I'
    '/xE6z+Rg/VNg9SzDV7Ypn5zGTek/7EfuwULHj9w/bcMZSbIJ0Cffn5tFeMYOkSrqPQnvknbzjvK3'
    '8+o0PVfYhrM8dZe1g5hX/zUh5mXgK4mGbcPpzaI/2+8hjbTV0xRrYCNwovTX+9PugfSgnEEahnXL'
    'fM18Rf9iqBjaEMXQhiiGNkQxtCGKoQ1RjH8CAAD//2xeElfQ/VCOAAAAAElFTkSuQmCC';

const String _vg002 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAADo0lEQVR4nOyY34sbVRTHPxGptikU'
    'FRFEsYNgXhJ/wFSDEX8UERy1KuJDQdQHRVAQRKJCCSLBB41UUVt8Ef0DLAWFEcoq/kjaILNVmrzk'
    'xasVX8Tigo1VBEdOPVOmo+6m3buzd5f7ecnsvdl7T+73e889d87B4xReEMfwgjiGF8QxvCCO4QVx'
    'DC+IY3hBHMML4hheEMfwgjiGF8Qxzl3tANYSQRRuBQwwMnFydaFvN/AM8LGJk6jQNwRuAK4wcXJ0'
    'sTkqKxX8f9GrGQn0KaAJXAAsAAeAp9uT4KcyYzlbgij8VhYWuMjEyUKu/QhQA06kpBd+F8//pe2b'
    'gV9ESBMnVy01ftkp6zxAftCjQAg8CdwBvFtyHMthTtftxqwhiMJLgDqwD9hSoVLPff8mzURzswx+'
    'KmUNqo3/dW9rOrLi3vYk2A/szzUd7tXMNTKHjfFLQhb2cV3oWNtu02zzNrBT+45o3825/1uS/BmS'
    'ufcd4EdAttdede89dn/TaUhO3WRrsHqzkwI7gMeAO4FjwKvjYfd1S1N8AqS5hRa2S1oycXIwiMIf'
    'tG+v9smzpK9PZxn8lCCt6ehf7h1UG1bd26uZjcDzwF2AHJCb1Qi2eR94CXgZuB/YXW92jo6H3X3L'
    'HdjEybEgCr8BtgVReL6Jk9+B24Ev9St94Fb+SWVitG3AfP68WYylqiyr7gXeU9e+JkHqYXcf8JzF'
    'OYQD42H3TX3+qt7sSEp5QnO8DcTt1wHXB1H4vaw9kM0nguwMovBK4HJgw6zpitPOkE2NjVRW3L13'
    'A2+0J0E3a+jVzEOW5xAOF/4+CDxicXwR5FktTLZq22f62dfPFnCZPp+5IFRKca+4aUevZmR7/wpE'
    'OodtThT+lnSxxeL4nwN/qiA/y1qlpCcP8ZR0XKGyoKnqUo1lMOvA+bJX3PtWazrqtqajuDUdHdJd'
    'YpOHgd+AD4GPgIt1R9qmGHdWNVrBxMkUkMueXA6vBb7I7h36eUhTmpS/fRMnf8w6dv4MOeneQbWx'
    'Yu5tT4J5LauL2L6gFue4BUgszyFpaBcgh/qLhb6+Fi/VM71j5QUR9+5R9x4HPlD3fm0n/lLZXm92'
    'dmlef1Ddeq/lOea0ktuQOz8y+lrhMWu5m1Hqq5My0HvIC1IB6ZkoOf6V8bC7Z7Vjm4X1+nLx+HjY'
    'fWC1gzgb1uvr9zW789erIGsWL4jHsxh+hziGF8QxvCCO4QVxDC+IY3hBHMML4hheEMf4OwAA///D'
    'Wu2kz2xDZgAAAABJRU5ErkJggg==';

const String _vg003 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAAEqklEQVR4nOyae2gc1RfHP/vLT5ul'
    'SlYKjdqtULO1DRKrjhkf4B8qavFFFV1bEB/4h9g/VLCCBI0IpYIF/UNRwScmKqaI1oqtj0Ktj+rE'
    'wccqqzKpaDZqIrYbsR014shdzqTTZfOYmWxmspkPhLtz5+y9Z+bbe+45d/s/EmJFIkjMSASJGYkg'
    'MSMRJGYkgsSMRJCYkQgSMxJBYkYiSMxIBIkZ/4/agXpQaGttAZ4ALgXSwM6OgeHVUfs1HRpSEGAT'
    'sBZ4BBgA/ojaoXlNoa31x0JbayFqP4Jw2Aoxm/UmUtwM3Ah0AEdN8t1OzTY+rb+LgTge+DxqJ4Iw'
    'LoiI8SpwuXQNAvuBpVXf+QX4BBieXVenR+HExSmgCfg3al+CkHI/mGn9VuAxeZArNdt4XfovA7ZK'
    'RnaTZhvP+Z0kk7UWA0PA9+VS7qQJbIpADlhSLuVGgjxMoa31KUD52+rt7xgYTgUZbyL6Otsd+Xgc'
    '8DuwAVgHtMn7s4BXgM35/qKv/cub9l4v7ZuuGArNNt4AdsjluiAPIC/4HWB5JmudWn1f+lYqm6Bi'
    'CEqQNfJ5N3C2/NWLM4GPgPvF/yOABcDJQDfwQV9n+0I/A3oFOUXar2rYfe1xICi90q6tcS8v7Ysh'
    'xlcr4WP1J5f7q67rwdPACuBeEUStzLOAt+X+KuB2PwN6N/UF0jbVsDuyyiYIr0n6qV7+3VX3rgEO'
    'is1cYhFwXb6/+IKnb6Svs12t0r3AscAVkoZPC+8K+Vbac2vYnSOtFczvStg6KHF1WSZrneH2Z7LW'
    '6bJ3bC2XcnOtXthbJUaFfH/RBrbL5Qo/A3pXSA/wgFpyZlp/GHgSGANuUSmu2Lwcyn14HrhBwpab'
    'Ms9IuIqI9ye5Nyhti58BD60QByXCh3J1h+wb3wF3St8eHDb79diL47ALKCkRWpZYbuZzNfCbA2+F'
    'GTsiBie5NyatrwxvXBDtT+MvHC4CitL1N2DLJt+Fw/kVmxCMDuVUSviSqm1SKfRM1jpNUsW+0VJu'
    'LMzYERHqfdTi8LOsVGVltAOPa7axfqYnE1S2dZfUC/9I31wMV3Wh+vjdTdF66jVhuZT7EvgCOA+4'
    'EPjBccZD5bynWhD37Gq12axPdo4VFrW5q3Clq9UxOpRzZnJwVZl3DAyvmckxZ4vq4/ceyaq6SdFt'
    'pnW3X72wfZWNHTZptrEn5LwqRD0oNU8SrjyMrxCzWU/LBn6ghl1KiiAV93ebaf2CkPMekKShUC7l'
    'ap0MzFsqK8RM6ycA7wLLgS3yr7bssWuW4/guVcsB9wE7Q8x7rfyS1xv+ERoLN2Q9KmJs02wjP4Ht'
    'DjOtN0nxqAWdMJO1FkqWpVLqZ4OO06i4grghaNsU9vuk9VUzZLLW0bJnqDrkYqk9usql3K/+XY6e'
    'fH9xymIv31/cCGz0O7YriPtjzlRl/lXSfuZznib57iKp1Dc4Dg/5HGNeUFHaTOtb5AhjRMV3zTZ2'
    'eY3MtL4KuEdsFJdotrE9Eo8bHFeQpcB7wDLpV8L8LMftWU99orKj2zTbeCY6lxubQz/hqkIwxXpJ'
    'bVcCx8hZjdo3vpEsrFezjZ+idTkhYRZJ/itpzPgvAAD//3qoKpzBUosqAAAAAElFTkSuQmCC';

const String _vg004 =
    'iVBORw0KGgoAAAANSUhEUgAAAGQAAAAmCAYAAAAycj4zAAAD9ElEQVR4nOyZXYhbRRSAv4lJmw0o'
    '6oNF/MeioChIiyDq3YduIwgqqOBPoav1wT+4ohCLcNEpXtCaF4lvWhFU7FP7Iha5xJ/EsmwX+qSC'
    'tfiPICio2O6PSXdkbiclZhN3b3aSe4X5YHcmc+CcQ86ZM2cmORyZwgUkY7iAZAwXkIzhApIxXEAy'
    'hgtIxnAByRguIBnDBSRj5MdtUJZrykwPyMi/d9z2s47bIUNQyhWrpVzxsVHo/tcOqU5OdbL37Eqj'
    'fmIUBtPEK4S/AJuarUAMq2NCbNwA3A/stevdadwOSYgQ4gvgYuC1Uq6oSrniHzb1u4AkRCl1vZk+'
    'rZSaUEptsql/7Id6FypF20OzoJYWS6Kop209t60/zYCcGoVSLx9uQFABHgIuB3RJeR/Fc0BrFDZt'
    'Miggqjo59SzwCLAZOAnM6a610qgftmR7SW6vCQTTwJOALgXLwHHgPeBVGfnJM1CwH7gb+AF4I16B'
    'MoLZ/8Ou7HeG6Cx6HXgZ+Av4GJgHtul5dXLqRku2FxDsA94CtgK6e9G14DrgJWBGlmvnJVHoFcI7'
    'TTA+R3FtsxU80WwFj6O4BvgWuMSS7yOjX0AKwB3ALZVGfWulUd8OXAEcMrLdlmzrL28X8AGgL4i3'
    'AvcBnxn5DSbDkzBtxj3NdnCys9hsB0vAC5b8xiTtRov6zjCoZFUrjfpM50OlUV+oTk6FwO3ATZZs'
    'Xwi8LSN/untRlmsHgE9MgO6R5doWGflH16jz9O5VNFZIFEcQcUm00Vl+CewoieIsgon55cW6BZ0x'
    'g5w71GftuBkvsGUcCHoXZOTrw/7FrqUdCfTpFvRUsx381itotoOWKcHrR8VnXhERJ84+KzoNg3bI'
    'd33WOgfsWZZsfyMj/6cBsk+NveKZrF87/9W9Wemy5tXijDmXrDNoh/w9CmM9fD9IICO/1ZUUmxPo'
    '/FU3B14+PLdX4OVDnXwr1rNGmjf11crH72ZM8iXOxf8FN6+QCLakfO9aE2kGZLUHvoIZlxPofMeM'
    '0suHpc6ilw+1rj3JXRw/aWbMOavIzzfjn2tV2GwFB71CeDC+iwi+8grhh0a0zZThY8DVw7s8etLc'
    'IVcOEshyTWf3ZebjsURaVfw0vtuUxJ3mTvURKm6j59br9KhJc4dcKsu1q2Tkf91HdluXb0eSKDXt'
    '7Svmr5ed5i+zpP38vjd+z+pClmu61X2+a+nd8buVHkP/cjYsXb+p/wxcpJMaeBP40ZSpp8yziWa/'
    'jPwHx+1jmqRZsvRt9y7gYd0I9ZHPAo+m4FeqpFWy9C45LCN/F/CAnpsn/hPAUeAZHSQZ+XaeOhyO'
    'YUn7UHf04AKSMVxAMoYLSMb4JwAA//9XffFTqrw8LQAAAABJRU5ErkJggg==';
