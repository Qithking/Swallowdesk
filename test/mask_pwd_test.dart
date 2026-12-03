import 'package:flutter_test/flutter_test.dart';
import 'package:swallowdesk/theme.dart';

/// 口令掩码回归（2026-12-03 二轮）：前后 2 位明文 + 中间 4 星遮挡
void main() {
  group('maskPwd 口令掩码', () {
    test('8 位临时口令：前 2 明文 + 中间 4 星 + 后 2 明文，总长不变', () {
      expect(maskPwd('50d285dd'), '50****dd');
      expect(maskPwd('50d285dd').length, 8);
    });
    test('更长口令：仅前后 2 位明文', () {
      expect(maskPwd('abcdefgh1234'), 'ab****34');
    });
    test('短口令（<8）不足以按规则遮挡：整体逐字掩码', () {
      expect(maskPwd('abc'), '•••');
      expect(maskPwd('abcdef'), '•' * 6);
      expect(maskPwd(''), '');
    });
    test('按 Unicode 字符位处理（非字节）', () {
      expect(maskPwd('一二三四五六七八'), '一二****七八');
    });
  });
}
