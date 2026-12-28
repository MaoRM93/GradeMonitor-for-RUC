import 'dart:async';
import 'dart:convert';
import 'package:grademonitor/core/service/update_verifier.dart';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/storage/app_prefs_storage.dart';
import 'package:grademonitor/core/service/update_service.dart';
import 'package:path/path.dart' as p;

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

  test('暂停后从已写入位置继续，取消后清理断点',()async{
    payload=Uint8List.fromList(List.generate(2097152,(i)=>i%251));
    final part=File(p.join(tempDir.path,'update.zip.part'));
    for(final cancel in [false,true]){
      final task=UpdateDownload();
      await expectLater(UpdateService().downloadRelease(asset(),task:task,
        destinationDirectory:tempDir,onProgress:(n,total){
          if(n>0 && !task.paused) task.pause();
        }),throwsA(anything));
      expect(part.lengthSync(),inExclusiveRange(0,payload.length));
      if(cancel){
        task.cancel();
        expect(part.existsSync(),isFalse);
      }else{
        final offset=part.lengthSync();
        final path=await UpdateService().downloadRelease(asset(),task:task,destinationDirectory:tempDir);
        expect(rangeRequests.last,'bytes=$offset-');
        expect(File(path).readAsBytesSync(),payload);
        File(path).deleteSync();
      }
    }
  });

  test('下载中取消不会切换到备用源或遗留文件',()async{
    final task=UpdateDownload();
    await expectLater(UpdateService().downloadRelease(asset(),task:task,
      destinationDirectory:tempDir,onProgress:(n,total)=>task.cancel()),throwsA(anything));
    expect(tempDir.listSync(),isEmpty);
  });

  test('主源只返回少量数据时备用源可先完成',()async{
    payload=Uint8List(1024*1024);
    final slow=await HttpServer.bind(InternetAddress.loopbackIPv4,0);
    addTearDown(()=>slow.close(force:true));
    final hold=Completer<void>();
    addTearDown(hold.complete);
    slow.listen((req)async{
      req.response.contentLength=payload.length;
      req.response.add([1]);
      await req.response.flush();
      await hold.future;
    });
    final file=await UpdateService().downloadRelease(ReleaseAsset(name:'update.zip',
      url:'http://127.0.0.1:${slow.port}/update.zip',size:payload.length,
      fallbackUrls:[asset().url]),destinationDirectory:tempDir).timeout(const Duration(seconds:5));
    expect(File(file).readAsBytesSync(),payload);
  });

  test('完整临时包也必须通过摘要校验',()async{
    final part=File(p.join(tempDir.path,'update.zip.part'));
    await part.writeAsBytes(payload);
    await expectLater(UpdateService().downloadRelease(ReleaseAsset(name:'update.zip',url:asset().url,
      size:payload.length,digest:'sha256:${'0'*64}'),destinationDirectory:tempDir),throwsA(predicate((e)=>e.toString().contains('SHA-256'))));
    expect(tempDir.listSync(),isEmpty);
  });

  test('隐藏签名清单后无残留标题',(){
    expect(UpdateVerifier.stripManifestBlocks('正文\n\n## 安装包更新签名\n\n```text\ngm-release-v1\nsig=mock\n```'),'正文');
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

  test('parses CNB __NEXT_DATA__ releases including is_prerelease flags', () {
    final nextData = jsonEncode({
      'props': {
        'pageProps': {
          'initialState': {
            'slug': {
              'repo': {
                'releases': {
                  'list': {
                    'data': {
                      'releases': [
                        {
                          'tag_ref': 'refs/tags/111.0.0.105-beta.1',
                          'title': '111.0.0.105-beta.1',
                          'body': 'Beta notes',
                          'is_prerelease': true,
                          'is_draft': false,
                          'assets': [
                            {
                              'name': 'GradeMonitor_111.0.0.105-beta.1_Android.apk',
                              'path': '/Roaming593/GradeMonitor/-/releases/download/111.0.0.105-beta.1/GradeMonitor_111.0.0.105-beta.1_Android.apk',
                              'size_in_byte': 12345,
                              'hash_value': 'abc123',
                            },
                          ],
                        },
                        {
                          'tag_ref': 'refs/tags/111.0.0.103',
                          'title': '111.0.0.103',
                          'body': 'Stable notes',
                          'is_prerelease': false,
                          'is_draft': false,
                          'assets': [],
                        },
                      ],
                    },
                  },
                },
              },
            },
          },
        },
      },
    });
    final html =
        '<html><script id="__NEXT_DATA__" type="application/json">$nextData</script></html>';

    final parsed = UpdateService.parseReleasesFromCnbHtml(html);
    expect(parsed.length, 2);
    expect(parsed.first['tag_name'], '111.0.0.105-beta.1');
    expect(parsed.first['prerelease'], isTrue);
    final firstAssets = parsed.first['assets'] as List;
    expect(
      (firstAssets.first as Map)['browser_download_url'],
      'https://cnb.cool/Roaming593/GradeMonitor/-/releases/download/111.0.0.105-beta.1/GradeMonitor_111.0.0.105-beta.1_Android.apk',
    );
  });

  test('checkForUpdate respects Beta switch across GitHub and CNB prereleases', () async {
    final prevDebugPath = AppPrefsStorage.debugFilePath;
    AppPrefsStorage.debugFilePath = p.join(tempDir.path, 'app_prefs.json');
    AppPrefsStorage.reload();
    UpdateService().setCurrentVersionForTesting('111.0.0.103');
    UpdateService.primaryLatestLoaderOverride = () async => null;
    UpdateService.githubReleasesLoaderOverride = () async => [
      {
        'tag_name': 'v111.0.0.104-beta.1',
        'prerelease': true,
        'draft': false,
        'body': 'GitHub beta release',
        'assets': [
          {
            'name': 'GradeMonitor_111.0.0.104-beta.1_Android.apk',
            'browser_download_url': 'https://github.com/example/beta1.apk',
            'size': 100,
          },
        ],
      },
      {
        'tag_name': 'v111.0.0.103',
        'prerelease': false,
        'draft': false,
        'body': 'Stable release',
        'assets': [
          {
            'name': 'GradeMonitor_111.0.0.103_Android.apk',
            'browser_download_url': 'https://github.com/example/stable.apk',
            'size': 100,
          },
        ],
      },
    ];
    UpdateService.cnbReleasesLoaderOverride = () async => [
      {
        'tag_name': '111.0.0.105-beta.2',
        'prerelease': true,
        'draft': false,
        'body': 'CNB beta release',
        'assets': [
          {
            'name': 'GradeMonitor_111.0.0.105-beta.2_Android.apk',
            'browser_download_url': 'https://cnb.cool/example/beta2.apk',
            'size': 100,
          },
        ],
      },
    ];
    UpdateService.platformOverride = 'android';
    addTearDown(() {
      UpdateService.platformOverride = null;
      UpdateService.primaryLatestLoaderOverride = null;
      UpdateService.githubReleasesLoaderOverride = null;
      UpdateService.cnbReleasesLoaderOverride = null;
      AppPrefsStorage.debugFilePath = prevDebugPath;
      AppPrefsStorage.reload();
    });

    // 关闭 Beta 开关：跳过 prerelease，仅命中正式版 111.0.0.103
    AppPrefsStorage.write(AppPrefsStorage.updateCheckBetaUpdates, false);
    final stableOnly = await UpdateService().checkForUpdate();
    expect(stableOnly.ok, isTrue);
    expect(stableOnly.hasUpdate, isFalse);
    expect(stableOnly.latestVersion, '111.0.0.103');
    expect(stableOnly.isPrerelease, isFalse);
    expect(UpdateService.isBetaBuild.value, isFalse);
    UpdateService().setCurrentVersionForTesting('111.0.0.104');
    await UpdateService().checkForUpdate();
    expect(UpdateService.isBetaBuild.value, isTrue);
    await UpdateService().checkForUpdate(includePrerelease: true);
    expect(UpdateService.isBetaBuild.value, isTrue);
    UpdateService().setCurrentVersionForTesting('111.0.0.103');

    // 开启 Beta 开关：识别 CNB 与 GitHub 的 prerelease，选中最高版本 111.0.0.105-beta.2
    AppPrefsStorage.write(AppPrefsStorage.updateCheckBetaUpdates, true);
    final withBeta = await UpdateService().checkForUpdate();
    expect(withBeta.ok, isTrue);
    expect(UpdateService.isBetaBuild.value, isFalse);
    expect(withBeta.hasUpdate, isTrue);
    expect(withBeta.latestVersion, '111.0.0.105-beta.2');
    expect(withBeta.isPrerelease, isTrue);
    expect(withBeta.source, '国内源（CNB）');

    // 若仅 GitHub prerelease 更新更高，也能识别 GitHub prerelease
    UpdateService.cnbReleasesLoaderOverride = () async => [];
    final ghBeta = await UpdateService().checkForUpdate();
    expect(ghBeta.ok, isTrue);
    expect(ghBeta.hasUpdate, isTrue);
    expect(ghBeta.latestVersion, '111.0.0.104-beta.1');
    expect(ghBeta.isPrerelease, isTrue);
    expect(ghBeta.source, '国际源（GitHub）');
  });

  test('checkForUpdate directly detects latest stable CNB release when Beta is off', () async {
    final prevDebugPath = AppPrefsStorage.debugFilePath;
    AppPrefsStorage.debugFilePath = p.join(tempDir.path, 'app_prefs_cnb.json');
    AppPrefsStorage.reload();
    AppPrefsStorage.write(AppPrefsStorage.updateCheckBetaUpdates, false);
    UpdateService().setCurrentVersionForTesting('110.1.0.208');

    var primaryCalled = false;
    var githubCalled = false;
    UpdateService.primaryLatestLoaderOverride = () async {
      primaryCalled = true;
      return {
        'tag_name': '110.1.0.208',
        'body': 'Stale primary',
        'assets': [
          {
            'name': 'GradeMonitor_110.1.0.208_Android_universal.apk',
            'browser_download_url': 'https://cnb.cool/example/old.apk',
            'size': 100,
          },
        ],
      };
    };
    UpdateService.githubReleasesLoaderOverride = () async {
      githubCalled = true;
      return [
        {
          'tag_name': '110.1.0.208',
          'prerelease': false,
          'draft': false,
          'body': 'Stale GitHub',
          'assets': [
            {
              'name': 'GradeMonitor_110.1.0.208_Android_universal.apk',
              'browser_download_url': 'https://github.com/example/old.apk',
              'size': 100,
            },
          ],
        },
      ];
    };
    UpdateService.cnbReleasesLoaderOverride = () async => [
      {
        'tag_name': '110.1.0.208',
        'prerelease': false,
        'draft': false,
        'body': 'Old CNB',
        'assets': [
          {
            'name': 'GradeMonitor_110.1.0.208_Android_universal.apk',
            'browser_download_url': 'https://cnb.cool/example/208.apk',
            'size': 100,
          },
        ],
      },
      {
        'tag_name': '111.0.0.125',
        'prerelease': false,
        'draft': false,
        'body': 'Latest CNB release',
        'assets': [
          {
            'name': 'GradeMonitor_111.0.0.125_Android.apk',
            'browser_download_url':
                'https://cnb.cool/Roaming593/GradeMonitor/-/releases/download/111.0.0.125/GradeMonitor_111.0.0.125_Android.apk',
            'size': 100,
          },
        ],
      },
      {
        'tag_name': '111.0.0.130-beta.1',
        'prerelease': true,
        'draft': false,
        'body': 'CNB beta release',
        'assets': [
          {
            'name': 'GradeMonitor_111.0.0.130-beta.1_Android.apk',
            'browser_download_url': 'https://cnb.cool/example/beta.apk',
            'size': 100,
          },
        ],
      },
    ];
    UpdateService.platformOverride = 'android';
    addTearDown(() {
      UpdateService.platformOverride = null;
      UpdateService.primaryLatestLoaderOverride = null;
      UpdateService.githubReleasesLoaderOverride = null;
      UpdateService.cnbReleasesLoaderOverride = null;
      AppPrefsStorage.debugFilePath = prevDebugPath;
      AppPrefsStorage.reload();
    });

    final result = await UpdateService().checkForUpdate();
    expect(result.ok, isTrue);
    expect(result.hasUpdate, isTrue);
    expect(result.latestVersion, '111.0.0.125');
    expect(result.source, '国内源（CNB）');
    expect(result.isPrerelease, isFalse);
    expect(primaryCalled, isFalse);
    expect(githubCalled, isFalse);

    // 当 CNB 不可达时，仍可回退到主通道 latest.json
    UpdateService.cnbReleasesLoaderOverride = () async => null;
    UpdateService().setCurrentVersionForTesting('110.1.0.204');
    final fallbackResult = await UpdateService().checkForUpdate();
    expect(fallbackResult.ok, isTrue);
    expect(fallbackResult.hasUpdate, isTrue);
    expect(fallbackResult.latestVersion, '110.1.0.208');
    expect(fallbackResult.source, '国内源');
    expect(primaryCalled, isTrue);
  });
}
