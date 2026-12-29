import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grademonitor/backend/service/portal/portal_download_service.dart';

import 'package:grademonitor/backend/utils/http_session.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('gm_portal_dl_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  group('PortalDownloadService (T20-T22)', () {
    test('HTTP 会话携带测试 Cookie，逐跳读取重定向和附件', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final session = HttpSession()
        ..setCookie('sid', 'demo', domain: server.address.address);
      addTearDown(session.close);
      server.listen((request) async {
        final response = request.response;
        if (!request.cookies.any((c) => c.name == 'sid' && c.value == 'demo')) {
          response.statusCode = 401;
        } else if (request.uri.path == '/start') {
          response.statusCode = 302;
          response.headers.set('location', '/report.pdf');
        } else {
          response.headers.set('content-type', 'application/pdf');
          response.add([37, 80, 68, 70]);
        }
        await response.close();
      });
      final uri = Uri.parse('http://127.0.0.1:${server.port}/start');
      final first = await PortalDownloadService.fetchWithSession(session, uri);
      expect(first.statusCode, 302);
      expect(first.location, '/report.pdf');
      final file = await PortalDownloadService.fetchWithSession(
        session, uri.resolve(first.location),
      );
      expect(file.statusCode, 200);
      expect(file.contentType, 'application/pdf');
      expect(file.bytes, [37, 80, 68, 70]);
    });

    test('T20: 受信认证附件正常下载并清理文件名', () async {
      final result = await PortalDownloadService.download(
        url: 'https://v.ruc.edu.cn/files/../../report%202026.pdf',
        outputDir: tempDir,
        fetcher: (uri) async => PortalDownloadResponse(
          statusCode: 200,
          contentType: 'application/pdf',
          bytes: <int>[0x25, 0x50, 0x44, 0x46],
        ),
      );
      expect(result.ok, isTrue);
      expect(result.file, isNotNull);
      expect(result.file!.existsSync(), isTrue);
      expect(result.file!.path.contains('..'), isFalse);
      expect(result.file!.readAsBytesSync(), <int>[0x25, 0x50, 0x44, 0x46]);
    });

    test('T21: 下载过程中退出或取消会终止并清理临时文件', () async {
      var cancelled = false;
      final result = await PortalDownloadService.download(
        url: 'https://v.ruc.edu.cn/files/transcript.pdf',
        outputDir: tempDir,
        isCancelled: () => cancelled,
        fetcher: (uri) async {
          cancelled = true;
          return PortalDownloadResponse(
            statusCode: 200,
            contentType: 'application/pdf',
            bytes: <int>[1, 2, 3],
          );
        },
      );
      expect(result.ok, isFalse);
      expect(result.cancelled, isTrue);
      expect(tempDir.listSync(), isEmpty);
    });

    test('T22: 重定向到非许可来源或返回登录页时阻止下载', () async {
      final redirectBlocked = await PortalDownloadService.download(
        url: 'https://v.ruc.edu.cn/download?id=1',
        outputDir: tempDir,
        fetcher: (uri) async => PortalDownloadResponse(
          statusCode: 302,
          location: 'https://evil.example.com/steal.pdf',
        ),
      );
      expect(redirectBlocked.ok, isFalse);
      expect(redirectBlocked.errorCode, 'untrusted_redirect');

      final loginPageBlocked = await PortalDownloadService.download(
        url: 'https://v.ruc.edu.cn/download?id=2',
        outputDir: tempDir,
        fetcher: (uri) async => PortalDownloadResponse(
          statusCode: 200,
          contentType: 'text/html; charset=utf-8',
          bytes: '<html>login</html>'.codeUnits,
        ),
      );
      expect(loginPageBlocked.ok, isFalse);
      expect(loginPageBlocked.errorCode, 'session_expired');
    });
  });
}
