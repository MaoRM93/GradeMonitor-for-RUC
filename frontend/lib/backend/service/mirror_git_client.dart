/// 纯 Dart 扩展远端单提交分支推送工具（零 Flutter 依赖）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

class MirrorPublishException implements Exception {
  const MirrorPublishException(this.message);

  final String message;

  @override
  String toString() => 'MirrorPublishException: $message';
}

class MirrorGitClient {
  MirrorGitClient._();

  /// 将更新后的状态文件覆盖推送到指定孤儿分支（不留历史记录，不落盘令牌）。
  ///
  /// 未显式传入的同分支文件会自动从当前远端分支继承保留；
  /// 仅在临时目录使用瞬态 `GIT_ASKPASS`。
  static Future<void> pushFiles({
    required String token,
    required String repoUrl,
    required String branch,
    required Map<String, String> files,
    String username = 'git',
  }) async {
    final cleanToken = token.trim();
    if (cleanToken.isEmpty) {
      throw const MirrorPublishException('缺少扩展通道访问令牌');
    }
    if (repoUrl.trim().isEmpty || branch.trim().isEmpty) {
      throw const MirrorPublishException('扩展通道未配置目标仓库或分支');
    }
    if (files.isEmpty) {
      throw const MirrorPublishException('至少需要提供一个待推送文件');
    }

    final tmpDir = await Directory.systemTemp.createTemp('gm_mirror_push_');
    try {
      final askPassFile = await _createAskPassScript(tmpDir);
      final gitEnv = Map<String, String>.from(Platform.environment)
        ..['GIT_TERMINAL_PROMPT'] = '0'
        ..['GIT_ASKPASS'] = askPassFile.path
        ..['GM_GIT_USERNAME'] = username
        ..['GM_GIT_TOKEN'] = cleanToken;

      final repoDir = Directory(p.join(tmpDir.path, 'repo'));

      final cloneRes = await _runGit(
        <String>[
          'clone',
          '--depth',
          '1',
          '--branch',
          branch,
          repoUrl,
          repoDir.path,
        ],
        workingDirectory: tmpDir.path,
        environment: gitEnv,
      );

      final mergedFiles = <String, String>{};
      if (cloneRes.exitCode == 0) {
        for (final entity in repoDir.listSync()) {
          if (entity is! File) continue;
          final name = p.basename(entity.path);
          if (name.startsWith('.')) continue;
          mergedFiles[name] = entity.readAsStringSync(encoding: utf8);
        }
      } else {
        if (repoDir.existsSync()) {
          repoDir.deleteSync(recursive: true);
        }
        repoDir.createSync(recursive: true);
        final initRes = await _runGit(
          <String>['init'],
          workingDirectory: repoDir.path,
          environment: gitEnv,
        );
        if (initRes.exitCode != 0) {
          throw MirrorPublishException('git init 失败：${initRes.stderr}');
        }
      }

      mergedFiles.addAll(files);

      final orphanRes = await _runGit(
        <String>['checkout', '--orphan', '_gm_clean_branch'],
        workingDirectory: repoDir.path,
        environment: gitEnv,
      );
      if (orphanRes.exitCode != 0) {
        throw MirrorPublishException('创建孤儿分支失败：${orphanRes.stderr}');
      }

      for (final entity in repoDir.listSync()) {
        if (p.basename(entity.path) == '.git') continue;
        entity.deleteSync(recursive: true);
      }

      mergedFiles.forEach((name, content) {
        File(p.join(repoDir.path, name)).writeAsStringSync(
          content,
          encoding: utf8,
          flush: true,
        );
      });

      final addRes = await _runGit(
        <String>['add', '-A'],
        workingDirectory: repoDir.path,
        environment: gitEnv,
      );
      if (addRes.exitCode != 0) {
        throw MirrorPublishException('git add 失败：${addRes.stderr}');
      }

      final commitRes = await _runGit(
        <String>[
          '-c',
          'user.name=sync',
          '-c',
          'user.email=sync@localhost',
          'commit',
          '-m',
          'sync',
        ],
        workingDirectory: repoDir.path,
        environment: gitEnv,
      );
      if (commitRes.exitCode != 0) {
        throw MirrorPublishException('git commit 失败：${commitRes.stderr}');
      }

      final pushRes = await _runGit(
        <String>['push', '--force', repoUrl, 'HEAD:refs/heads/$branch'],
        workingDirectory: repoDir.path,
        environment: gitEnv,
      );
      if (pushRes.exitCode != 0) {
        throw MirrorPublishException('推送扩展通道失败：${pushRes.stderr}');
      }
    } finally {
      try {
        if (tmpDir.existsSync()) {
          tmpDir.deleteSync(recursive: true);
        }
      } catch (_) {}
    }
  }

  static Future<File> _createAskPassScript(Directory dir) async {
    if (Platform.isWindows) {
      final bat = File(p.join(dir.path, 'askpass.cmd'));
      bat.writeAsStringSync(
        '@echo off\r\n'
        'echo %~1 | findstr /i "Username" >nul && (echo %GM_GIT_USERNAME%& exit /b 0)\r\n'
        'echo %GM_GIT_TOKEN%\r\n',
        encoding: utf8,
      );
      return bat;
    }
    final sh = File(p.join(dir.path, 'askpass.sh'));
    sh.writeAsStringSync(
      '#!/bin/sh\n'
      'case "\$1" in\n'
      '  *Username*) printf "%s\\n" "\$GM_GIT_USERNAME" ;;\n'
      '  *) printf "%s\\n" "\$GM_GIT_TOKEN" ;;\n'
      'esac\n',
      encoding: utf8,
    );
    await Process.run('chmod', <String>['700', sh.path]);
    return sh;
  }

  static Future<ProcessResult> _runGit(
    List<String> args, {
    required String workingDirectory,
    required Map<String, String> environment,
  }) {
    return Process.run(
      'git',
      args,
      workingDirectory: workingDirectory,
      environment: environment,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
  }
}
