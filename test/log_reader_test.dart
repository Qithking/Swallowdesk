/// 日志读取面测试（spec 2026-12-08：独立 LogReader seam）：
/// 1) 内存替身双接口：写入后读取倒序、截断、脏行跳过
/// 2) 生产读取实现：tmp 目录小容量注入触发轮换 → 跨文件倒序合并、
///    截断上限、空目录空结果、目录切换后指向新目录
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, debugPrintThrottled;
import 'package:flutter_test/flutter_test.dart';
import 'package:swallowdesk/logger.dart';

/// 合成一行 JSONL（ts 可指定，便于断言倒序）
String line(String ts, {String tag = 't', String? action, String? msg}) =>
    jsonEncode({
      'ts': ts,
      'level': 'info',
      'tag': tag,
      'action': ?action,
      'msg': ?msg,
    });

void main() {
  group('内存替身（MemoryStorage 双接口）', () {
    test('写入后读取：倒序（最新在前）+ 字段解析', () {
      final st = MemoryStorage();
      st.appendLine(line('2026-12-08T09:00:01.000', action: 'connect'));
      st.appendLine(line('2026-12-08T09:00:02.000', msg: 'second'));
      final r = st.readLatest();
      expect(r.entries, hasLength(2));
      expect(r.truncated, isFalse);
      expect(r.entries.first.msg, 'second'); // 最新在前
      expect(r.entries.last.action, 'connect');
    });

    test('截断：超过上限保最近并标记 truncated', () {
      final st = MemoryStorage();
      for (var i = 0; i < 5; i++) {
        st.appendLine(line('2026-12-08T09:00:0$i.000'));
      }
      final r = st.readLatest(maxLines: 3);
      expect(r.truncated, isTrue);
      expect(r.entries, hasLength(3));
      // 保最近：截掉的是最旧的三条之外的头部？——倒序取前 3 = 最新 3 条
      expect(r.entries.first.msg, null);
      expect(DateTime.parse(r.entries.first.ts.toIso8601String()).second, 4);
    });

    test('脏行跳过：JSON 破损 / 缺字段不中断', () {
      final st = MemoryStorage();
      st.appendLine('not-json');
      st.appendLine(jsonEncode({'ts': 'bad-ts', 'level': 'info', 'tag': 't'}));
      st.appendLine(line('2026-12-08T09:00:01.000', msg: 'ok'));
      final r = st.readLatest();
      expect(r.entries, hasLength(1));
      expect(r.entries.first.msg, 'ok');
    });
  });

  group('生产读取实现（SizeRotatingLogReader）', () {
    late Directory tmp;
    late SizeRotatingStorage storage;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('log_reader_test');
      storage = SizeRotatingStorage(dir: tmp.path, maxBytes: 1024, maxFiles: 3);
      debugPrint = (String? message, {int? wrapWidth}) {}; // 静音文件实现的 debugPrint
    });

    tearDown(() async {
      if (await tmp.exists()) await tmp.delete(recursive: true);
      debugPrint = debugPrintThrottled;
    });

    test('跨文件倒序合并：轮换后读到历史文件内容', () {
      // 4 行 × ~250B ≈ 1KB 触发 1 次轮换 → 当前 + .1 两个文件
      for (var i = 1; i <= 4; i++) {
        storage.appendLine(line('2026-12-08T09:00:0$i.000', msg: 'row$i'));
      }
      final reader = SizeRotatingLogReader(dir: tmp.path, maxFiles: 3);
      final r = reader.readLatest();
      expect(r.truncated, isFalse);
      expect(r.entries.map((e) => e.msg).toList(), ['row4', 'row3', 'row2', 'row1']);
    });

    test('截断：上限生效并标记 truncated', () {
      for (var i = 1; i <= 4; i++) {
        storage.appendLine(line('2026-12-08T09:00:0$i.000', msg: 'row$i'));
      }
      final r = SizeRotatingLogReader(dir: tmp.path).readLatest(maxLines: 2);
      expect(r.truncated, isTrue);
      expect(r.entries.map((e) => e.msg).toList(), ['row4', 'row3']);
    });

    test('目录不存在 / 空目录：空结果不抛', () {
      final missing = SizeRotatingLogReader(dir: '${tmp.path}/no-such-dir').readLatest();
      expect(missing.entries, isEmpty);
      expect(missing.truncated, isFalse);
      expect(SizeRotatingLogReader(dir: tmp.path).readLatest().entries, isEmpty);
    });

    test('目录切换：新 reader 指向新目录（装配同步口径）', () {
      final other = Directory('${tmp.parent.path}/log_reader_test_other')..createSync();
      addTearDown(() => other.deleteSync(recursive: true));
      // 旧目录写 1 行
      storage.appendLine(line('2026-12-08T09:00:01.000', msg: 'old-dir'));
      // 新目录的存储写 1 行
      final st2 = SizeRotatingStorage(dir: other.path, maxBytes: 1024, maxFiles: 3);
      st2.appendLine(line('2026-12-08T09:00:02.000', msg: 'new-dir'));
      expect(
        SizeRotatingLogReader(dir: other.path).readLatest().entries.map((e) => e.msg),
        ['new-dir'],
        reason: '切换目录后读取面只看新目录内容',
      );
    });
  });
}
