/// 日志系统测试（test/logger_test.dart）：
/// 1) 调用点行为：AppLogger + MemoryStorage 断言 log/user 的级别/字段
/// 2) 脱敏硬约束：password/pwd/token/secret/text/content/body 类键值遮蔽
/// 3) 滚动策略：tmp 目录小容量参数注入加速（1KB×3；默认参数保持 5MB×5）
/// 4) 记录开关：关闭后 log/user 直接 no-op 不产生新行
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, debugPrintThrottled;
import 'package:flutter_test/flutter_test.dart';
import 'package:swallowdesk/logger.dart';

/// JSONL 行解析辅助
Map<String, Object?> row(String line) => jsonDecode(line) as Map<String, Object?>;

void main() {
  group('调用点行为（MemoryStorage 断言级别/字段）', () {
    test('log：级别/分域/摘要/fields/本地时区 ts', () {
      final logger = AppLogger(storage: MemoryStorage(), flushThreshold: 1);
      logger.warn('auth', '连接失败：超时', fields: {'peer': 'AB12CD34'});
      final lines = (logger.storage as MemoryStorage).lines;
      expect(lines, hasLength(1));
      final r = row(lines.first);
      expect(r['level'], 'warn');
      expect(r['tag'], 'auth');
      expect(r['msg'], '连接失败：超时');
      expect((r['fields'] as Map)['peer'], 'AB12CD34');
      // ts 为 ISO 8601 本地时区（无 Z 后缀）
      expect(DateTime.parse(r['ts'] as String).isUtc, isFalse);
    });

    test('user：level=info / tag=user / 行内带 action 且无 msg', () {
      final logger = AppLogger(storage: MemoryStorage(), flushThreshold: 1);
      logger.user('connect', fields: {'peer': 'AB12CD34', 'ok': true});
      final r = row((logger.storage as MemoryStorage).lines.first);
      expect(r['level'], 'info');
      expect(r['tag'], 'user');
      expect(r['action'], 'connect');
      expect(r.containsKey('msg'), isFalse);
      expect((r['fields'] as Map)['ok'], true);
    });

    test('error 级别可记录', () {
      final logger = AppLogger(storage: MemoryStorage(), flushThreshold: 1);
      logger.error('backend', '基座未就绪');
      expect(row((logger.storage as MemoryStorage).lines.first)['level'], 'error');
    });

    test('队列 flush：阈值触发批量落盘', () {
      final logger = AppLogger(storage: MemoryStorage(), flushThreshold: 3);
      logger.info('a', '1');
      expect((logger.storage as MemoryStorage).lines, isEmpty); // 阈值前驻留队列
      logger.info('a', '2');
      logger.info('a', '3'); // 达到阈值 → 批量 flush
      expect((logger.storage as MemoryStorage).lines, hasLength(3));
    });
  });

  group('脱敏（spec 硬约束）', () {
    test('sanitizeFields：password/pwd/token/secret/text/content/body 键值遮蔽', () {
      final out = sanitizeFields({
        'password': 'p@ss',
        'PWD': 'x',
        'accessToken': 'tk',
        'my_secret': 's',
        'textContent': 'c',
        'body': 'b',
        // 非敏感键保留原值
        'peer': 'AB12CD34',
        'bytes': 1024,
      });
      for (final k in ['password', 'PWD', 'accessToken', 'my_secret', 'textContent', 'body']) {
        expect(out[k], redactedValue, reason: '敏感键 $k 应被遮蔽');
      }
      expect(out['peer'], 'AB12CD34');
      expect(out['bytes'], 1024);
    });

    test('log/user 落盘行的 fields 同样脱敏', () {
      final logger = AppLogger(storage: MemoryStorage(), flushThreshold: 1);
      logger.info('t', 'm', fields: {'textContent': 'secret-value', 'peer': 'P1'});
      logger.user('clip.toggle', fields: {'token': 'tk', 'on': true});
      final lines = (logger.storage as MemoryStorage).lines;
      expect((row(lines.first)['fields'] as Map)['textContent'], redactedValue);
      expect((row(lines.first)['fields'] as Map)['peer'], 'P1');
      expect((row(lines.last)['fields'] as Map)['token'], redactedValue);
      expect((row(lines.last)['fields'] as Map)['on'], true);
    });

    test('fields 为空时不落 fields 键', () {
      final logger = AppLogger(storage: MemoryStorage(), flushThreshold: 1);
      logger.info('t', 'm');
      expect(row((logger.storage as MemoryStorage).lines.first).containsKey('fields'),
          isFalse);
    });
  });

  group('滚动（小容量注入加速：1KB×3；默认 5MB×5 不变）', () {
    late Directory tmp;
    late SizeRotatingStorage storage;
    // ~250B/行的合成行（不含文件内容，仅占位文本）
    final line = jsonEncode({
      'ts': '2026-12-07T09:00:00.000',
      'level': 'info',
      'tag': 't',
      'msg': 'x' * 200,
    });

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('logger_test');
      storage = SizeRotatingStorage(dir: tmp.path, maxBytes: 1024, maxFiles: 3);
      // 静音文件实现内的 debugPrint（滚动用例写几十行，避免测试输出刷屏）
      debugPrint = (String? message, {int? wrapWidth}) {};
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
      debugPrint = debugPrintThrottled;
    });

    List<File> logFiles() =>
        tmp.listSync().whereType<File>().where((f) => f.path.endsWith('.log')).toList()
          ..sort((a, b) => a.path.compareTo(b.path));

    test('写满单文件 → 新文件（轮换不出新内容）', () {
      // 12 行 ≈ 3KB：轮换 2 次产出 .1/.2，未达删除阈值 → 不丢行
      for (var i = 0; i < 12; i++) {
        storage.appendLine(line);
      }
      final logs = logFiles();
      expect(logs.length, 3, reason: '当前 + 历史 .1/.2');
      final totalLines = logs.fold<int>(
          0, (n, f) => n + f.readAsStringSync().trim().split('\n').length);
      expect(totalLines, 12, reason: '未超保留总量时不得丢行');
    });

    test('超过保留数 → 删最旧；总量 ≤ 上限', () {
      // 32 行 ≈ 8KB → 多次轮换且删除最旧历史
      for (var i = 0; i < 32; i++) {
        storage.appendLine(line);
      }
      final logs = logFiles();
      expect(logs.length, lessThanOrEqualTo(3), reason: '文件数不得超过保留上限');
      // 总字节数 ≤ 3 × 1KB + 单行容差（轮换边界行）
      final total = logs.fold<int>(0, (n, f) => n + f.lengthSync());
      expect(total, lessThanOrEqualTo(1024 * 3 + line.length + 1));
      final names = logs.map((f) => f.uri.pathSegments.last).toList();
      expect(names.contains('swallowdesk.log'), isTrue, reason: '当前文件始终存在');
      expect(names.contains('swallowdesk.1.log'), isTrue, reason: '轮换后的上一文件');
      expect(names.contains('swallowdesk.3.log'), isFalse, reason: '超出保留数的最旧文件应被删除');
    });

    test('clear 清空目录下全部日志文件', () {
      for (var i = 0; i < 12; i++) {
        storage.appendLine(line);
      }
      expect(logFiles(), isNotEmpty);
      storage.clear();
      expect(logFiles(), isEmpty);
    });

    test('默认参数 = 5MB × 5（spec 生产口径）', () {
      final s = SizeRotatingStorage(dir: tmp.path);
      expect(s.maxBytes, 5 * 1024 * 1024);
      expect(s.maxFiles, 5);
    });
  });

  group('记录开关', () {
    test('enabled=false 后 log/user 直接 no-op 不产生新行', () {
      final logger = AppLogger(storage: MemoryStorage(), flushThreshold: 1);
      logger.info('a', 'before');
      expect((logger.storage as MemoryStorage).lines, hasLength(1));
      logger.enabled = false;
      logger.info('a', 'after');
      logger.warn('a', 'warn-after');
      logger.user('act');
      logger.flush();
      expect((logger.storage as MemoryStorage).lines, hasLength(1),
          reason: '关闭后不得产生新行');
      // 重新开启后恢复记录
      logger.enabled = true;
      logger.user('resume');
      expect((logger.storage as MemoryStorage).lines, hasLength(2));
    });
  });
}
