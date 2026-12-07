/// 应用日志系统（双层接口：分级记录层 AppLogger → 存储落盘层 LogStorage）。
///
/// - 生产装配 = AppLogger + SizeRotatingStorage（单文件 5MB、保留 5 个，写满轮换删最旧）
/// - 测试/断言 = AppLogger + MemoryStorage（内存收集，便于逐行解析断言）
/// - 行格式 JSONL：{"ts":..,"level":..,"tag":..,"action":..,"msg":..,"fields":{..}}
///   （ts 为 ISO 8601 本地时区；action 仅 user() 关键操作携带；msg 仅 log() 摘要携带）
/// - 脱敏硬约束：fields 键名含 password/pwd/token/secret/text/content/body（大小写不敏感）
///   → 值一律遮蔽为 `<redacted>`；口令明文/消息正文/文件内容/剪贴板内容严禁入日志
///   （调用点只记元数据：设备代码、时长、字节数、成败与错误摘要）
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;

/// 敏感键名片段：fields 键名包含任一片段（大小写不敏感）即脱敏
const List<String> sensitiveKeyFragments = <String>[
  'password', 'pwd', 'token', 'secret', 'text', 'content', 'body',
];

/// 脱敏后的占位值
const String redactedValue = '<redacted>';

/// shared_preferences 持久化键：记录开关 / 日志目录（装配与设置页共用）
const logEnabledPrefKey = 'swallowdesk.log.enabled';
const logDirPrefKey = 'swallowdesk.log.dir';

/// fields 脱敏（公开便于测试）：键名含敏感片段 → 值遮蔽；其余键原样保留
Map<String, Object?> sanitizeFields(Map<String, Object?>? fields) {
  if (fields == null || fields.isEmpty) return const <String, Object?>{};
  final out = <String, Object?>{};
  fields.forEach((String k, Object? v) {
    final lower = k.toLowerCase();
    final sensitive = sensitiveKeyFragments.any(lower.contains);
    out[k] = sensitive ? redactedValue : v;
  });
  return out;
}

/// 日志级别（info / warn / error 三级）
enum AppLogLevel { info, warn, error }

/// 存储落盘层抽象：只负责「追加一行 / 清空」，失败降级由 AppLogger 层统一捕获
abstract class LogStorage {
  /// 追加一行 JSONL 文本（不含换行符）
  void appendLine(String line);

  /// 清空全部日志文件
  void clear();
}

/// 生产存储：单文件 5MB 滚动、保留 5 个、写满轮换删最旧（参数可注入便于测试）。
/// 落盘同时 debugPrint 输出，保持现有调试体验。
class SizeRotatingStorage implements LogStorage {
  SizeRotatingStorage({
    required this.dir,
    this.maxBytes = 5 * 1024 * 1024,
    this.maxFiles = 5,
    this.filePrefix = 'swallowdesk',
  });

  /// 日志目录（默认 ~/Library/Logs/Swallowdesk 或 %APPDATA%\Swallowdesk\logs）
  final String dir;

  /// 单文件大小上限（字节）
  final int maxBytes;

  /// 保留文件数（当前文件 + 历史编号 1..maxFiles-1）
  final int maxFiles;

  final String filePrefix;

  /// 历史编号文件路径（index 0 = 当前文件）
  String _path(int index) {
    final name = index == 0 ? '$filePrefix.log' : '$filePrefix.$index.log';
    return '$dir${Platform.pathSeparator}$name';
  }

  @override
  void appendLine(String line) {
    // 首写时再建目录（构造期不产生副作用，便于测试与装配）
    Directory(dir).createSync(recursive: true);
    final current = File(_path(0));
    // 当前文件已写满 → 先轮换再写，保证新文件从头开始
    if (current.existsSync() && current.lengthSync() >= maxBytes) {
      _rotate();
    }
    debugPrint(line); // 文件实现同时 debugPrint，保持现有调试体验
    current.writeAsStringSync('$line\n', mode: FileMode.append);
  }

  /// 轮换：删最旧 → 历史编号后移 → 当前文件让位为 .1
  void _rotate() {
    final oldest = File(_path(maxFiles - 1));
    if (oldest.existsSync()) oldest.deleteSync();
    for (var i = maxFiles - 2; i >= 1; i--) {
      final src = File(_path(i));
      if (src.existsSync()) src.renameSync(_path(i + 1));
    }
    final current = File(_path(0));
    if (current.existsSync()) current.renameSync(_path(1));
  }

  @override
  void clear() {
    final d = Directory(dir);
    if (!d.existsSync()) return;
    for (final entity in d.listSync()) {
      if (entity is File && entity.uri.pathSegments.last.startsWith(filePrefix)) {
        entity.deleteSync();
      }
    }
  }
}

/// 测试/断言用内存存储：收集行文本，便于逐行解析断言
class MemoryStorage implements LogStorage {
  final List<String> lines = <String>[];

  @override
  void appendLine(String line) => lines.add(line);

  @override
  void clear() => lines.clear();
}

/// 默认日志目录：macOS = ~/Library/Logs/Swallowdesk；Windows = %APPDATA%\Swallowdesk\logs
String defaultLogDir() {
  if (Platform.isWindows) {
    final appData = Platform.environment['APPDATA'];
    return '${appData ?? '.'}${Platform.pathSeparator}Swallowdesk'
        '${Platform.pathSeparator}logs';
  }
  // macOS：~ 展开为用户真实路径
  final home = Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'] ?? '.';
  return '$home${Platform.pathSeparator}Library${Platform.pathSeparator}Logs'
      '${Platform.pathSeparator}Swallowdesk';
}

/// 分级记录层：内存队列 + 定时/阈值 flush 异步写入；开关关闭后 log/user 直接 no-op
class AppLogger {
  AppLogger({
    required this.storage,
    this.flushThreshold = 8,
    this.flushInterval = const Duration(seconds: 3),
  });

  /// 存储层（可替换：设置页改日志目录时切换实现）
  LogStorage storage;

  /// 记录开关：关闭后 log/user 直接 no-op
  bool enabled = true;

  /// 队列达到阈值即 flush / 定时兜底 flush
  final int flushThreshold;
  final Duration flushInterval;

  final List<String> _queue = <String>[];
  Timer? _timer;

  /// 通用记录：级别 + 分域 tag + 摘要 + 元数据 fields（自动脱敏）
  void log(AppLogLevel level, String tag, String message,
      {Map<String, Object?>? fields}) {
    _write(level: level, tag: tag, message: message, fields: fields);
  }

  /// 关键用户操作记录（level=info，tag=user，行内带 action）
  void user(String action, {Map<String, Object?>? fields}) {
    _write(level: AppLogLevel.info, tag: 'user', action: action, fields: fields);
  }

  /// 级别便捷方法（省去调用点手写枚举）
  void info(String tag, String message, {Map<String, Object?>? fields}) =>
      log(AppLogLevel.info, tag, message, fields: fields);
  void warn(String tag, String message, {Map<String, Object?>? fields}) =>
      log(AppLogLevel.warn, tag, message, fields: fields);
  void error(String tag, String message, {Map<String, Object?>? fields}) =>
      log(AppLogLevel.error, tag, message, fields: fields);

  /// 组装 JSONL 行并入队（开关关闭 no-op；fields 过敏感键脱敏）
  void _write({
    required AppLogLevel level,
    required String tag,
    String? message,
    String? action,
    Map<String, Object?>? fields,
  }) {
    if (!enabled) return;
    final row = <String, Object?>{
      'ts': DateTime.now().toIso8601String(), // ISO 8601 本地时区
      'level': level.name,
      'tag': tag,
      'action': ?action, // 仅 user() 关键操作携带（null 省略该键）
      'msg': ?message,
      if (fields != null && fields.isNotEmpty) 'fields': sanitizeFields(fields),
    };
    _enqueue(jsonEncode(row));
  }

  void _enqueue(String line) {
    _queue.add(line);
    _timer ??= Timer(flushInterval, flush);
    if (_queue.length >= flushThreshold) flush();
  }

  /// 把队列中的行写入存储层；存储失败静默降级（catch 后 debugPrint，不抛不崩）
  void flush() {
    _timer?.cancel();
    _timer = null;
    if (_queue.isEmpty) return;
    final lines = List.of(_queue);
    _queue.clear();
    for (final line in lines) {
      try {
        storage.appendLine(line);
      } catch (e) {
        debugPrint('[logger] 日志落盘失败：$e');
      }
    }
  }
}
