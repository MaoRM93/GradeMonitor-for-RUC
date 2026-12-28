import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// POSIX 的 Dart 文件锁按进程持有，无法互斥同一进程中的多个 isolate。
/// flock 按独立打开的文件描述持锁，关闭或进程退出时由系统释放。
abstract final class CounterLock {
  static final _lib = DynamicLibrary.process();
  static final _open = _lib
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>),
        Pointer<Void> Function(Pointer<Utf8>, Pointer<Utf8>)
      >('fopen');
  static final _fd = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('fileno');
  static final _close = _lib
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('fclose');
  static final _flock = _lib
      .lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>(
        'flock',
      );

  static T run<T>(String path, T Function() action) {
    if (Platform.isWindows) {
      final handle = File(path).openSync(mode: FileMode.append);
      try {
        _acquire(() {
          try {
            handle.lockSync(FileLock.exclusive);
            return true;
          } on FileSystemException {
            return false;
          }
        });
        return action();
      } finally {
        handle.closeSync();
      }
    }
    final file = using(
      (arena) => _open(
        path.toNativeUtf8(allocator: arena),
        'a'.toNativeUtf8(allocator: arena),
      ),
    );
    if (file == nullptr) throw const FileSystemException('无法打开统计锁');
    try {
      final fd = _fd(file);
      if (fd < 0) throw const FileSystemException('无法获取统计锁句柄');
      const lockEx = 2, lockNb = 4;
      _acquire(() => _flock(fd, lockEx | lockNb) == 0);
      return action();
    } finally {
      _close(file);
    }
  }

  static void _acquire(bool Function() attempt) {
    final timer = Stopwatch()..start();
    while (!attempt()) {
      if (timer.elapsedMilliseconds >= 250) {
        throw const FileSystemException('获取统计锁超时');
      }
      sleep(const Duration(milliseconds: 1));
    }
  }
}
