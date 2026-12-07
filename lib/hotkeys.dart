/// 全局快捷键（ticket 07）：系统级热键注册——应用在后台时按键生效。
///
/// 底层 = macOS Carbon RegisterEventHotKey / Windows RegisterHotKey，
/// 属系统热键注册 API，不依赖辅助功能/输入监控权限（那类权限用于模拟
/// 按键/监听全局事件）；组合被占用等注册失败由调用方 toast 引导。
/// 绑定持久化 shared_preferences（HotKey 自带 toJson/fromJson）。
library;

import 'dart:convert' show jsonDecode, jsonEncode;
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _revealPrefKey = 'hotkey.reveal';

/// 呼出主窗默认绑定：⌘⇧K（Windows: Win+Shift+K，无系统级占用）
HotKey defaultRevealHotKey() => HotKey(
      key: PhysicalKeyboardKey.keyK,
      modifiers: [HotKeyModifier.meta, HotKeyModifier.shift],
      scope: HotKeyScope.system,
    );

/// 快捷键展示文本：macOS 符号（⌘⇧K）/ Windows 文字（Win+Shift+K）
String hotkeyLabel(HotKey hk) {
  final mods = hk.modifiers ?? const <HotKeyModifier>[];
  if (Platform.isMacOS) {
    const syms = {
      HotKeyModifier.meta: '⌘',
      HotKeyModifier.control: '⌃',
      HotKeyModifier.alt: '⌥',
      HotKeyModifier.shift: '⇧',
      HotKeyModifier.fn: 'Fn',
      HotKeyModifier.capsLock: '⇪',
    };
    return [for (final m in mods) syms[m]!, hk.logicalKey.keyLabel.toUpperCase()].join();
  }
  const names = {
    HotKeyModifier.meta: 'Win',
    HotKeyModifier.control: 'Ctrl',
    HotKeyModifier.alt: 'Alt',
    HotKeyModifier.shift: 'Shift',
    HotKeyModifier.fn: 'Fn',
    HotKeyModifier.capsLock: 'CapsLock',
  };
  return [...[for (final m in mods) names[m]!], hk.logicalKey.keyLabel].join('+');
}

/// 全局快捷键装配器（当前仅一条：呼出主窗）
class GlobalHotkeys {
  GlobalHotkeys({required this.onReveal});

  /// 呼出主窗动作（show + focus；init/rebind 注册的回调共用）
  final Future<void> Function() onReveal;

  HotKey? _reveal;

  /// 当前呼出主窗绑定（未装配时回默认值，供设置页展示）
  HotKey get reveal => _reveal ?? defaultRevealHotKey();

  /// 装配：读持久化绑定（缺失/损坏回退默认）→ 注册。
  /// 注册失败仅上报不阻断启动（组合被占用等不拦主窗功能）；
  /// 修改路径（rebind）冲突即时反馈。
  Future<void> init({void Function(String msg)? onError}) async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_revealPrefKey);
      _reveal = raw == null
          ? defaultRevealHotKey()
          : HotKey.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      _reveal = defaultRevealHotKey();
    }
    try {
      await HotKeyManager.instance.register(_reveal!, keyDownHandler: (_) => onReveal());
    } catch (e) {
      onError?.call('全局快捷键注册失败：$e');
    }
  }

  /// 修改绑定：注销旧注册 → 注册新绑定 → 持久化。
  /// 新绑定注册失败（冲突）回滚旧注册后上抛，调用方 toast；原绑定不丢失。
  Future<void> rebind(HotKey hk) async {
    final old = _reveal;
    if (old != null) {
      try {
        await HotKeyManager.instance.unregister(old);
      } catch (_) {}
    }
    try {
      await HotKeyManager.instance.register(hk, keyDownHandler: (_) => onReveal());
    } catch (_) {
      if (old != null) {
        try {
          await HotKeyManager.instance.register(old, keyDownHandler: (_) => onReveal());
        } catch (_) {}
      }
      rethrow;
    }
    _reveal = hk;
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_revealPrefKey, jsonEncode(hk.toJson()));
  }

  /// 退出注销（widget 销毁路径显式调用；进程退出时 OS 自动回收热键注册兜底）
  Future<void> dispose() => HotKeyManager.instance.unregisterAll();
}
