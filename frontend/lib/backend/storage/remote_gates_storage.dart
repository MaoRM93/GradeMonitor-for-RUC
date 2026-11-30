/// 远程功能组开关下发：用 GitHub Release 当指令总线。
///
/// ## 为什么复用 Release
///
/// 客户端本来就每小时拉一次 `GET /repos/{repo}/releases`，读 Release 是**匿名**的，
/// 不需要任何令牌。写 Release 需要仓库写权限——那条边界已经存在，不需要新建服务端。
///
/// ## 号段与格式
///
/// 使用独立的 `control-v<rev>` 频道，`rev` 单调递增。正文里放一个围栏块：
///
/// ```text
/// gm-gates-v1
/// rev=7
/// issued_at=2026-11-16T00:00:00Z
/// Flag-1010=false
/// Flag-1066=false
/// sig=<base64 Ed25519 分离签名>
/// ```
///
/// 被签名的原文是 `sig=` 那一行之前的全部内容（含末尾换行），UTF-8 编码。
/// 签名用开发机钥匙串中的**专用控制私钥**；控制公钥内置于客户端。
///
/// ## 三道防线
///
/// 1. **验签**：`sig` 必须能通过内置公钥验证。没有私钥的人即使拿到仓库写权限
///    也签不出有效指令。
/// 2. **rev 单调**：只接受 `rev` 严格大于本地已应用值的包。这样即使有人删除
///    某个 `control-v` 发布，客户端也不会退回旧状态。
/// 3. **只覆盖它显式列出的键**：远程值写在 `feature_gates_remote.json`，与本地
///    `feature_gates.json` 分离；`effective = remote ?? local ?? true`。远程"开"
///    不会顶掉用户自己关掉的东西（除非远程明确提到那个键）。
///
/// ## 拉不到时的行为
///
/// **保持现状**，既不是全开也不是全关。断网、限流、验签失败、结构异常——一律
/// 沿用上一次成功应用的值（或本地值）。绝不能因为"没拉到配置"就把功能全关掉，
/// 那比远程关不掉严重得多。
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:grademonitor/core/logger/app_logger.dart';

import 'cache_storage.dart';
import 'feature_gates_storage.dart';
import 'telemetry_channel.dart';

/// 远程功能组开关（GitHub Releases 控制通道）存储、验签与刷新层。
class RemoteGatesStorage {
  RemoteGatesStorage._();

  static final AppLogger _logger = AppLogger('remote_gates_storage');

  /// 远程开关缓存文件路径（`feature_gates_remote.json`）。
  static String get remoteFile =>
      CacheStorage.getDataFilePath('feature_gates_remote.json');

  /// 控制通道独立信任根；绝不能复用安装包/通知的发布签名密钥。
  static const String publicKeyB64 =
      'RXjnAhiNV6SApn/CbIN1iY7k7+Y/bzLobV2CdeONS64=';

  /// 控制频道与 `app-v*` 更新频道严格分离；不能让控制发布被版本比较误认为更新。
  static const String tagPrefix = 'control-v';

  /// 围栏块首行 schema 标识。
  static const String schema = 'gm-gates-v1';

  static const String _releasesApi =
      'https://api.github.com/repos/MaoRM93/GradeMonitor-for-RUC/releases?per_page=50';

  static const Duration _timeout = Duration(seconds: 15);

  /// 匹配 ```` ```text ... ``` ```` 围栏块（兼容 LF 与 CRLF）。
  static final RegExp _fenceRe = RegExp(
    r'```[a-zA-Z]*\r?\n(.*?)```',
    dotAll: true,
  );

  // ------------------------------------------------------------------ 本地缓存

  /// 读取已应用的远程覆盖。返回 `{"rev": int, "gates": Map<String, bool>}`。
  static Map<String, dynamic> loadRemote() {
    final file = File(remoteFile);
    if (!file.existsSync()) {
      return <String, dynamic>{'rev': 0, 'gates': <String, bool>{}};
    }

    dynamic data;
    try {
      final rawText = file.readAsStringSync(encoding: utf8);
      data = jsonDecode(rawText);
    } catch (e) {
      _logger.warning('读取 feature_gates_remote.json 失败，按无覆盖处理: $e');
      return <String, dynamic>{'rev': 0, 'gates': <String, bool>{}};
    }

    if (data is! Map) {
      return <String, dynamic>{'rev': 0, 'gates': <String, bool>{}};
    }

    final defaultGates = FeatureGatesStorage.defaultGates;
    final rawGates = data['gates'];
    final gates = <String, bool>{};
    if (rawGates is Map) {
      rawGates.forEach((gid, value) {
        // 只保留当前版本注册表里存在的编号：旧版收到新编号应静默忽略
        if (gid is String &&
            defaultGates.containsKey(gid) &&
            value is bool) {
          gates[gid] = value;
        }
      });
    }

    final rawRev = data['rev'];
    var rev = 0;
    if (rawRev is int) {
      rev = rawRev;
    } else if (rawRev is num) {
      rev = rawRev.toInt();
    } else if (rawRev is String) {
      rev = int.tryParse(rawRev.trim()) ?? 0;
    }
    if (rev < 0) rev = 0;

    return <String, dynamic>{'rev': rev, 'gates': gates};
  }

  /// 写入一份完整的远程覆盖快照。只保留注册表内的键。
  static Map<String, dynamic> saveRemote(int rev, Map<String, bool> gates) {
    final defaultGates = FeatureGatesStorage.defaultGates;
    final clean = <String, bool>{
      for (final entry in gates.entries)
        if (defaultGates.containsKey(entry.key)) entry.key: entry.value,
    };
    final payload = <String, dynamic>{'rev': rev, 'gates': clean};
    CacheStorage.atomicWriteJson(remoteFile, payload);
    _logger.info('远程开关已应用：rev=$rev，${clean.length} 项覆盖');
    return payload;
  }

  /// 把一条增量指令合并进当前远程覆盖。
  ///
  /// 每条远程指令只带本次变动的 Flag；不能因为发布 Flag-A 而遗失此前
  /// Flag-B 的覆盖。空 Map 明确表示撤销全部远程覆盖。
  static Map<String, dynamic> mergeRemote(int rev, Map<String, bool> gates) {
    if (gates.isEmpty) {
      return saveRemote(rev, const <String, bool>{});
    }
    final current = loadRemote();
    final merged = Map<String, bool>.from(
      current['gates'] as Map<String, bool>,
    );
    final defaultGates = FeatureGatesStorage.defaultGates;
    for (final entry in gates.entries) {
      if (defaultGates.containsKey(entry.key)) {
        merged[entry.key] = entry.value;
      }
    }
    return saveRemote(rev, merged);
  }

  // ------------------------------------------------------------------ 生效值

  /// 本地值叠加远程覆盖后的最终开关表。
  ///
  /// `remote ?? local ?? true`：远程只管它显式列出的键。
  static Map<String, bool> effectiveGates() {
    return FeatureGatesStorage.effectiveGates();
  }

  // ------------------------------------------------------------------ 验签

  /// 解码内置（或测试注入的）Ed25519 公钥。
  static SimplePublicKey _publicKey(String keyB64) {
    final raw = base64Decode(keyB64);
    if (raw.length != 32) {
      throw ArgumentError('内置公钥长度异常（应为 32 字节）');
    }
    return SimplePublicKey(raw, type: KeyPairType.ed25519);
  }

  /// 仅剥离首尾的 `\n`，对齐 Python `str.strip("\n")` 语义。
  static String _stripNewlines(String input) {
    var start = 0;
    var end = input.length;
    while (start < end && input.codeUnitAt(start) == 0x0A) {
      start++;
    }
    while (end > start && input.codeUnitAt(end - 1) == 0x0A) {
      end--;
    }
    return input.substring(start, end);
  }

  /// 验证单个围栏块内部正文（不含 ```` ``` ```` 围栏行）。
  ///
  /// 成功返回 `{"rev": int, "gates": Map<String, bool>}`，任何异常都返回 `null`。
  static Future<Map<String, dynamic>?> verifyBlock(
    String block, {
    String? publicKeyB64Override,
  }) async {
    final normalized = block.replaceAll('\r\n', '\n');
    final stripped = _stripNewlines(normalized);
    if (stripped.isEmpty) {
      return null;
    }

    final lines = stripped.split('\n');
    if (lines.isEmpty || lines[0].trim() != schema) {
      return null;
    }

    int? sigIndex;
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].startsWith('sig=')) {
        sigIndex = i;
        break;
      }
    }
    if (sigIndex == null || sigIndex == 0) {
      _logger.warning('远程开关块缺少 sig，整包丢弃');
      return null;
    }

    final payload = '${lines.sublist(0, sigIndex).join('\n')}\n';
    final sigB64 = lines[sigIndex].substring('sig='.length).trim();

    try {
      final sigBytes = base64Decode(sigB64);
      if (sigBytes.length != 64) {
        _logger.warning('远程开关签名长度异常，整包丢弃');
        return null;
      }
      final pubKey = _publicKey(publicKeyB64Override ?? publicKeyB64);
      final ok = await Ed25519().verify(
        utf8.encode(payload),
        signature: Signature(sigBytes, publicKey: pubKey),
      );
      if (!ok) {
        _logger.warning('远程开关签名不匹配，整包丢弃');
        return null;
      }
    } catch (e) {
      _logger.warning('远程开关验签异常，整包丢弃: $e');
      return null;
    }

    int? rev;
    final defaultGates = FeatureGatesStorage.defaultGates;
    final gates = <String, bool>{};
    for (var i = 1; i < sigIndex; i++) {
      final line = lines[i];
      final eq = line.indexOf('=');
      if (eq < 0) continue;
      final key = line.substring(0, eq).trim();
      final value = line.substring(eq + 1).trim();
      if (key == 'rev') {
        final parsed = int.tryParse(value);
        if (parsed == null) {
          return null;
        }
        rev = parsed;
      } else if (defaultGates.containsKey(key)) {
        final lower = value.toLowerCase();
        if (lower == 'true') {
          gates[key] = true;
        } else if (lower == 'false') {
          gates[key] = false;
        }
      }
    }

    if (rev == null || rev <= 0) {
      return null;
    }
    return <String, dynamic>{'rev': rev, 'gates': gates};
  }

  /// 从 Release 正文（或裸围栏块内容）解析并验签远程开关指令块。
  ///
  /// - 若 [body] 包含 ```` ```...``` ```` 围栏块，遍历全部围栏块并返回通过验签且 `rev` 最大的那一条；
  /// - 若 [body] 不含围栏标记，则直接按裸块内容调用 [verifyBlock]。
  /// 成功返回 `{"rev": int, "gates": Map<String, bool>}`，无效则返回 `null`。
  static Future<Map<String, dynamic>?> parseAndVerifyBlock(
    String body, {
    String? publicKeyB64Override,
  }) async {
    final matches = _fenceRe.allMatches(body).toList();
    if (matches.isEmpty) {
      return verifyBlock(body, publicKeyB64Override: publicKeyB64Override);
    }

    Map<String, dynamic>? best;
    for (final match in matches) {
      final inner = match.group(1);
      if (inner == null) continue;
      final parsed = await verifyBlock(
        inner,
        publicKeyB64Override: publicKeyB64Override,
      );
      if (parsed == null) continue;
      if (best == null || (parsed['rev'] as int) > (best['rev'] as int)) {
        best = parsed;
      }
    }
    return best;
  }

  // ------------------------------------------------------------------ 联网刷新

  /// 优先从主配置通道拉取加密开关指令，不可用时回退到默认 Releases 通道。
  ///
  /// 返回 `{"applied": bool, "rev": int, "reason": String}`。任何失败都不抛异常
  /// ——调用方是定时器，不该被网络问题打断。
  static Future<Map<String, dynamic>> refresh({
    Dio? dio,
    bool allowGithubFallback = true,
  }) async {
    final current = loadRemote();
    final currentRev = current['rev'] as int;

    // 1) 主通道：密文配置（与通知共用一次请求缓存）
    final snapshot = await TelemetryChannel.fetchTelemetry(dio: dio);
    if (snapshot != null && snapshot.gatesBlock.trim().isNotEmpty) {
      final verified = await parseAndVerifyBlock(snapshot.gatesBlock);
      if (verified != null) {
        final rev = verified['rev'] as int;
        final gates = verified['gates'] as Map<String, bool>;
        if (rev <= currentRev) {
          _logger.info('远程开关：rev=$rev 不大于已应用的 $currentRev，忽略');
          return <String, dynamic>{
            'applied': false,
            'rev': currentRev,
            'reason': 'stale',
            'source': 'primary',
          };
        }
        saveRemote(rev, gates);
        return <String, dynamic>{
          'applied': true,
          'rev': rev,
          'reason': 'ok',
          'source': 'primary',
        };
      }
      _logger.warning('主配置通道内的开关块验签失败，尝试回退默认源');
    }

    if (!allowGithubFallback || !FeatureGatesStorage.gateEnabled('Flag-1068')) {
      return <String, dynamic>{
        'applied': false,
        'rev': currentRev,
        'reason': !allowGithubFallback
            ? (snapshot == null ? 'network' : 'none')
            : 'disabled',
      };
    }

    // 2) 兜底通道：默认 Releases（过渡期兼容）
    final client =
        dio ??
        Dio(
          BaseOptions(
            connectTimeout: _timeout,
            receiveTimeout: _timeout,
            sendTimeout: _timeout,
          ),
        );

    Response<dynamic> response;
    try {
      response = await client.get<dynamic>(
        _releasesApi,
        options: Options(
          headers: const <String, String>{
            'Accept': 'application/vnd.github+json',
            'X-GitHub-Api-Version': '2022-11-28',
          },
          receiveTimeout: _timeout,
          sendTimeout: _timeout,
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (e) {
      _logger.info('拉取远程开关失败（网络）：$e');
      return <String, dynamic>{
        'applied': false,
        'rev': currentRev,
        'reason': 'network',
      };
    } catch (e) {
      _logger.info('拉取远程开关失败（网络）：$e');
      return <String, dynamic>{
        'applied': false,
        'rev': currentRev,
        'reason': 'network',
      };
    } finally {
      if (dio == null) {
        client.close();
      }
    }

    final statusCode = response.statusCode ?? 0;
    if (statusCode < 200 || statusCode >= 300) {
      _logger.info('拉取远程开关失败（HTTP $statusCode）');
      return <String, dynamic>{
        'applied': false,
        'rev': currentRev,
        'reason': 'http',
      };
    }

    dynamic releases = response.data;
    if (releases is String) {
      try {
        releases = jsonDecode(releases);
      } catch (_) {
        return <String, dynamic>{
          'applied': false,
          'rev': currentRev,
          'reason': 'json',
        };
      }
    }
    if (releases is! List) {
      return <String, dynamic>{
        'applied': false,
        'rev': currentRev,
        'reason': 'shape',
      };
    }

    // 收集所有号段内的包，按 rev 取最大
    Map<String, dynamic>? best;
    for (final item in releases) {
      if (item is! Map) continue;
      final tag = (item['tag_name'] ?? '').toString();
      if (!tag.startsWith(tagPrefix)) continue;
      final body = (item['body'] ?? '').toString();
      for (final match in _fenceRe.allMatches(body)) {
        final inner = match.group(1);
        if (inner == null) continue;
        final parsed = await verifyBlock(inner);
        if (parsed == null) continue;
        if (best == null || (parsed['rev'] as int) > (best['rev'] as int)) {
          best = parsed;
        }
      }
    }

    if (best == null) {
      _logger.info('远程开关：未发现有效指令包');
      return <String, dynamic>{
        'applied': false,
        'rev': currentRev,
        'reason': 'none',
      };
    }

    final rev = best['rev'] as int;
    final gates = best['gates'] as Map<String, bool>;
    if (rev <= currentRev) {
      // 回滚防护：只接受严格更大的 rev
      _logger.info('远程开关：rev=$rev 不大于已应用的 $currentRev，忽略');
      return <String, dynamic>{
        'applied': false,
        'rev': currentRev,
        'reason': 'stale',
      };
    }

    // 每个 Release 块是完整快照；直接覆盖，确保首次获取的客户端完整同步。
    saveRemote(rev, gates);
    return <String, dynamic>{'applied': true, 'rev': rev, 'reason': 'ok'};
  }

  // ------------------------------------------------------------------ 签发

  /// 生成 UTC ISO-8601 时间戳（`YYYY-MM-DDTHH:MM:SSZ`）。
  static String _utcIsoNow() {
    final now = DateTime.now().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${now.year.toString().padLeft(4, '0')}-${two(now.month)}-${two(now.day)}'
        'T${two(now.hour)}:${two(now.minute)}:${two(now.second)}Z';
  }

  /// 构造待签名的纯文本载荷（含末尾换行），对应 Python `_block_with_key` 里的 `payload`。
  static String formatBlockPayload({
    required Map<String, bool> gates,
    required int rev,
    String? issuedAt,
  }) {
    final ts = (issuedAt != null && issuedAt.trim().isNotEmpty)
        ? issuedAt.trim()
        : _utcIsoNow();
    final defaultGates = FeatureGatesStorage.defaultGates;
    final sortedKeys = gates.keys.toList()..sort();
    final lines = <String>[schema, 'rev=$rev', 'issued_at=$ts'];
    for (final gid in sortedKeys) {
      if (defaultGates.containsKey(gid)) {
        lines.add('$gid=${gates[gid]! ? 'true' : 'false'}');
      }
    }
    return '${lines.join('\n')}\n';
  }

  /// 使用给定 Ed25519 私钥构造同一格式的签名围栏块，对应 Python `_block_with_key` / `build_block`。
  static Future<String> buildSignedBlock({
    required Map<String, bool> gates,
    required int rev,
    required SimpleKeyPair privateKey,
    String? issuedAt,
  }) async {
    final payload = formatBlockPayload(
      gates: gates,
      rev: rev,
      issuedAt: issuedAt,
    );
    final signature = await Ed25519().sign(
      utf8.encode(payload),
      keyPair: privateKey,
    );
    if (signature.bytes.length != 64) {
      throw StateError('签名长度为 ${signature.bytes.length} 字节，应为 64 字节');
    }
    final sigB64 = base64Encode(signature.bytes);
    return '```text\n${payload}sig=$sigB64\n```';
  }
}
