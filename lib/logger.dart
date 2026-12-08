/// 应用日志系统（双层接口：分级记录层 AppLogger → 存储落盘层 LogStorage；
/// 读取面与写入分离：查看界面走独立 LogReader seam）。
///
/// - 生产装配 = AppLogger + SizeRotatingStorage（单文件 5MB、保留 5 个，写满轮换删最旧）
///   + SizeRotatingLogReader（同目录同前缀文件集倒序读取）
/// - 测试/断言 = AppLogger + MemoryStorage（内存收集，便于逐行解析断言；双接口替身）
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

/// 测试/断言用内存存储：收集行文本，便于逐行解析断言；
/// 同时实现读取面（双接口替身：测试注入一个对象即可覆盖写入+读取两 seam）
class MemoryStorage implements LogStorage, LogReader {
  final List<String> lines = <String>[];

  @override
  void appendLine(String line) => lines.add(line);

  @override
  void clear() => lines.clear();

  @override
  LogReadResult readLatest({int maxLines = 2000}) {
    final entries = <LogEntry>[];
    for (final line in lines) {
      final e = parseLogLine(line);
      if (e != null) entries.add(e);
    }
    return sortAndTruncate(entries, maxLines);
  }
}

/// 倒序排序 + 上限截断（读取面共用尾部逻辑）
LogReadResult sortAndTruncate(List<LogEntry> entries, int maxLines) {
  entries.sort((a, b) => b.ts.compareTo(a.ts)); // 时间倒序（最新在前）
  final truncated = entries.length > maxLines;
  return LogReadResult(truncated ? entries.sublist(0, maxLines) : entries, truncated);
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

// ── 读取面（日志查看界面；spec 2026-12-08：与 LogStorage 读写分离的独立 seam）──

/// 解析后的日志条目（查看界面渲染数据源；fields 已是落盘脱敏后的内容，不再二次处理）
class LogEntry {
  final DateTime ts;
  final AppLogLevel level;
  final String tag;
  final String? action; // 仅 user() 行携带
  final String? msg; // 仅 log() 行携带
  final Map<String, Object?> fields;

  const LogEntry({
    required this.ts,
    required this.level,
    required this.tag,
    this.action,
    this.msg,
    this.fields = const {},
  });
}

/// 读取结果：倒序条目 + 是否发生截断（总条数超上限，界面据此显示「仅显示最近 N 行」）
class LogReadResult {
  final List<LogEntry> entries;
  final bool truncated;
  const LogReadResult(this.entries, this.truncated);
}

/// 默认读取上限（spec 决策：超量截断保最近，防大日志撑爆界面）
const int logReadMaxLines = 2000;

/// 日志读取 seam：倒序返回最近条目，覆盖当前文件与全部历史轮换文件
abstract class LogReader {
  LogReadResult readLatest({int maxLines = logReadMaxLines});
}

/// JSONL 行 → 日志条目（公开便于测试）；空行/脏行（JSON 破损、字段缺失）返回 null 跳过
LogEntry? parseLogLine(String line) {
  final s = line.trim();
  if (s.isEmpty) return null;
  try {
    final j = jsonDecode(s) as Map<String, Object?>;
    return LogEntry(
      ts: DateTime.parse(j['ts'] as String),
      level: AppLogLevel.values.byName(j['level'] as String),
      tag: j['tag'] as String? ?? '',
      action: j['action'] as String?,
      msg: j['msg'] as String?,
      fields: (j['fields'] as Map<String, Object?>?) ?? const <String, Object?>{},
    );
  } catch (_) {
    return null;
  }
}

/// 生产读取实现：与 SizeRotatingStorage 同目录同前缀的文件集（历史编号文件 +
/// 当前文件），合并解析后按时间倒序；单文件读取失败跳过不阻断整体
class SizeRotatingLogReader implements LogReader {
  SizeRotatingLogReader({
    required this.dir,
    this.maxFiles = 5,
    this.filePrefix = 'swallowdesk',
  });

  /// 日志目录（与写入实现保持同步：设置页切换目录时两者一并更换）
  final String dir;
  final int maxFiles;
  final String filePrefix;

  @override
  LogReadResult readLatest({int maxLines = logReadMaxLines}) {
    final d = Directory(dir);
    if (!d.existsSync()) return const LogReadResult(<LogEntry>[], false);
    // 目录下前缀匹配的日志文件按文件名排序：编号文件字典序在当前文件前
    // （'swallowdesk.1.log' < 'swallowdesk.log'），恰好构成 旧 → 新 读取顺序
    final files = d.listSync().whereType<File>().where((f) {
      final n = f.uri.pathSegments.last;
      return n.startsWith('$filePrefix.') && n.endsWith('.log');
    }).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final entries = <LogEntry>[];
    for (final f in files) {
      try {
        for (final line in f.readAsStringSync().split('\n')) {
          final e = parseLogLine(line);
          if (e != null) entries.add(e);
        }
      } catch (_) {
        // 单文件读失败跳过（权限/IO 异常），不阻断其余文件
      }
    }
    return sortAndTruncate(entries, maxLines);
  }
}
