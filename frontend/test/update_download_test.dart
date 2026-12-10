import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/core/service/update_service.dart';

void main() {
  late Directory tempDir;
  late HttpServer server;
  late Uint8List payload;
  var rangeRequests = <String>[];

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('update-download-test-');
    payload = Uint8List.fromList(
      List<int>.generate(128 * 1024, (index) => index % 251),
    );
    rangeRequests = <String>[];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) rangeRequests.add(range);
      final offset = range == null
          ? 0
          : int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
      final body = payload.sublist(offset);
      if (offset > 0) {
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $offset-${payload.length - 1}/${payload.length}',
        );
      }
      request.response.contentLength = body.length;
      request.response.add(body);
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await tempDir.delete(recursive: true);
  });

  ReleaseAsset asset() => ReleaseAsset(
    name: 'update.zip',
    url: 'http://${server.address.host}:${server.port}/update.zip',
    size: payload.length,
  );

  test('downloads a release asset and reports completion', () async {
    var lastReceived = 0;
    var lastTotal = 0;

    final path = await UpdateService().downloadRelease(
      asset(),
      destinationDirectory: tempDir,
      onProgress: (received, total) {
        lastReceived = received;
        lastTotal = total;
      },
    );

    expect(await File(path).readAsBytes(), payload);
    expect(lastReceived, payload.length);
    expect(lastTotal, payload.length);
    expect(rangeRequests, isEmpty);
  });

  test('resumes an existing partial download with a Range request', () async {
    final split = payload.length ~/ 3;
    final part = File(
      '${tempDir.path}${Platform.pathSeparator}update.zip.part',
    );
    await part.writeAsBytes(payload.sublist(0, split));

    final path = await UpdateService().downloadRelease(
      asset(),
      destinationDirectory: tempDir,
    );

    expect(await File(path).readAsBytes(), payload);
    expect(rangeRequests, ['bytes=$split-']);
    expect(part.existsSync(), isFalse);
  });

  test('parses highest-version Android APK URL from CNB releases HTML', () {
    const html = '''
      <a href="/Roaming593/GradeMonitor/-/releases/download/110.1.0.201/GradeMonitor_110.1.0.201_macOS_arm64.dmg">dmg</a>
      <a href="/Roaming593/GradeMonitor/-/releases/download/110.1.0.202/GradeMonitor_110.1.0.202_Android.apk">old apk</a>
      <a href="/Roaming593/GradeMonitor/-/releases/download/114.100/notice.apk">notice</a>
      <a href="/Roaming593/GradeMonitor/-/releases/download/110.1.0.204/GradeMonitor_110.1.0.204_Android.apk">latest apk</a>
    ''';

    expect(
      UpdateService.parseLatestAndroidApkFromCnbHtml(html),
      'https://cnb.cool/Roaming593/GradeMonitor/-/releases/download/110.1.0.204/GradeMonitor_110.1.0.204_Android.apk',
    );
    expect(
      UpdateService.parseLatestAndroidApkFromCnbHtml('<html></html>'),
      isNull,
    );
  });

  test('resolves CNB Android mirror URL from releases fallback list', () async {
    final releases = <Map<String, dynamic>>[
      {
        'tag_name': '110.1.0.205',
        'prerelease': false,
        'draft': false,
        'body': '',
        'assets': [
          {'name': 'GradeMonitor_110.1.0.205_macOS_arm64.dmg'},
        ],
      },
      {
        'tag_name': '110.1.0.204',
        'prerelease': false,
        'draft': false,
        'body': '',
        'assets': [
          {'name': 'GradeMonitor_110.1.0.204_macOS_arm64.dmg'},
          {'name': 'GradeMonitor_110.1.0.204_Android.apk'},
        ],
      },
      {
        'tag_name': '110.1.0.203',
        'prerelease': false,
        'draft': false,
        'body': '',
        'assets': [
          {'name': 'GradeMonitor_110.1.0.203_Android.apk'},
        ],
      },
    ];

    expect(
      await UpdateService.resolveAndroidMirrorUrlFromReleases(releases),
      'https://cnb.cool/Roaming593/GradeMonitor/-/releases/download/110.1.0.204/GradeMonitor_110.1.0.204_Android.apk',
    );
  });
}
