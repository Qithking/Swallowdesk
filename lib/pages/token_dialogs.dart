/// 口令管理对话框（FR-B3 签发 / FR-B4 设置 / FR-B5 两级撤销）。
///
/// 需求依据：
/// - FR-B3 签发口令：授予对象 / 能力通道 / 类型(临时/持久) / TTL / 确认模式 / 配额
/// - FR-B4 口令设置：类型切换 / 有效期重算 / 确认模式 / 配额上限（仅 out 方向）
/// - FR-B5 两级撤销：单口令撤销(jti 级 AUTH-005) / 按主体撤销全部(per-subject AUTH-004)
///
/// UI 基础设施：复用 widgets.dart 的 showAppDialog / DlgHead / DlgField / DlgActs / DlgInput
/// 数据模型：复用 data.dart 的 TokenIssueForm / TokenKind / ConfirmMode / ttlOptions / protoOptions
library;

import 'package:flutter/material.dart';

import '../data.dart';
import '../icons.dart';
import '../theme.dart';
import '../widgets.dart';

// ---------- FR-B3：签发口令对话框 ----------

/// 签发口令对话框（FR-B3）。
///
/// 字段：授予对象 / 能力通道 / 口令类型(临时/持久) / 有效期(临时时四档) /
/// 确认模式(auto/per-job/per-op) / 配额上限。
/// 选择通道后联动确认模式与配额默认值（capDefaultQuota）。
/// 返回填好的表单数据，调用方负责调基座签发 + 审计。
Future<TokenIssueForm?> showIssueTokenDialog(
  BuildContext context, {
  List<(String, String)> peers = const [],
}) async {
  final form = TokenIssueForm();
  // 如有已发现对端，预填首个
  if (peers.isNotEmpty) form.peer = peers.first.$2;

  final res = await showAppDialog<TokenIssueForm>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const DlgHead('签发口令',
              desc: '向对端签发能力令牌：选择对象、通道、类型与约束。签发即写审计 GRANT，对端在线后将收到通知。',
              deny: '临时口令到期自动失效并关闭关联通道；持久口令长期有效，仅可经撤销失效。'),
          // 授予对象
          DlgField('授予对象', peers.isEmpty
              ? DlgInput(TextEditingController(text: form.peer),
                  hint: '对端设备代码 xxxx-xxxx-xxxx-xxxx',
                  onChanged: (v) => form.peer = v.trim())
              : AppSelect<String>(
                  value: form.peer,
                  items: [for (final (sid, label) in peers) (sid, label)],
                  onChanged: (v) => setD(() => form.peer = v ?? form.peer),
                )),
          // 能力通道
          DlgField('能力通道', AppSelect<String>(
            value: form.proto,
            items: [for (final (name, proto) in protoOptions) (proto, name)],
            onChanged: (v) {
              if (v == null) return;
              form.proto = v;
              form.applyCapDefaults();
              setD(() {});
            },
          )),
          // 口令类型
          DlgField('口令类型', Row(children: [
            for (final (lb, k) in const [('临时口令', TokenKind.temp), ('持久口令', TokenKind.persist)])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _SegBtn(lb, on: form.kind == k, onTap: () => setD(() => form.kind = k)),
              ),
          ])),
          // 有效期（仅临时类型显示）
          if (form.kind == TokenKind.temp)
            DlgField('有效期', Row(children: [
              for (final (lb, secs) in ttlOptions)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _SegBtn(lb, on: form.ttlSecs == secs,
                      onTap: () => setD(() => form.ttlSecs = secs)),
                ),
            ])),
          // 确认模式
          DlgField('确认模式（管线第 11 步）', Row(children: [
            for (final (lb, m) in const [
              ('auto · 免确认', ConfirmMode.auto),
              ('per-job · 逐任务', ConfirmMode.perJob),
              ('per-op · 逐次', ConfirmMode.perOp),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _SegBtn(lb, on: form.confirm == m, onTap: () => setD(() => form.confirm = m)),
              ),
          ])),
          // 配额上限
          DlgField('配额上限', Row(children: [
            Expanded(
              child: Slider(
                value: form.quota.toDouble(),
                min: 0,
                max: form.proto.contains('print') ? 100 : (form.proto.contains('fs') ? 4096 : 256),
                divisions: form.proto.contains('print') ? 100 : (form.proto.contains('fs') ? 64 : 32),
                label: form.quota.toString(),
                onChanged: (v) => setD(() => form.quota = v.round()),
                activeColor: AppColors.accent,
              ),
            ),
            SizedBox(width: 50, child: Text('${form.quota}', style: mono(13, color: AppColors.accent))),
          ])),
          const SizedBox(height: 4),
          Text('超限即 QUO-001 拒绝并回滚；下限 = 已用量', style: TextStyle(fontSize: 11, color: AppColors.faint)),
          const SizedBox(height: 16),
          DlgActs(
            onCancel: () => Navigator.pop(ctx),
            okLabel: '签发',
            onOk: () {
              if (form.peer.isEmpty) {
                showAppToast(ctx, '请选择或输入授予对象');
                return;
              }
              Navigator.pop(ctx, form);
            },
          ),
        ],
      ),
    ),
  );
  return res;
}

// ---------- FR-B4：口令设置对话框 ----------

/// 口令设置对话框（FR-B4）。
///
/// 仅对 out 方向口令提供设置：
/// ① 类型单选（临时/持久，含语义说明）
/// ② 有效期（仅临时显示，自保存时刻起算 exp 重算）
/// ③ 确认模式（标注"管线第 11 步 · 超时默认拒"）
/// ④ 配额上限滑杆（下限 = 已用量）
/// ⑤ 二级撤销入口（FR-B5："撤销该对端全部口令"）
///
/// [onRevokeSubject] 二级撤销回调：调用方执行 per-subject 世代推进 + 审计。
/// 返回设置变更结果，调用方逐项比对差异并写审计。
Future<TokenSettingsResult?> showTokenSettingsDialog(
  BuildContext context, {
  required String peerLabel,
  required String proto,
  required TokenKind currentKind,
  required int currentTtlSecs,
  required ConfirmMode currentConfirm,
  required int currentQuota,
  required int usedQuota,
  Future<void> Function()? onRevokeSubject,
}) async {
  TokenKind kind = currentKind;
  int ttlSecs = currentTtlSecs;
  ConfirmMode confirm = currentConfirm;
  int quota = currentQuota;

  final res = await showAppDialog<TokenSettingsResult?>(
    context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setD) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          DlgHead('口令设置',
              desc: '对端：$peerLabel ｜ 通道：$proto',
              deny: '持久→临时切换后徽章转倒计时；临时→持久切换后转为"长期有效"。保存时仅变更项写审计。'),
          // ① 口令类型
          DlgField('口令类型', Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              for (final (lb, k) in const [('临时口令', TokenKind.temp), ('持久口令', TokenKind.persist)])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _SegBtn(lb, on: kind == k, onTap: () => setD(() => kind = k)),
                ),
            ]),
            const SizedBox(height: 4),
            Text(kind == TokenKind.temp ? '限时授权：到期自动失效并关闭关联通道' : '长期有效，直至撤销',
                style: TextStyle(fontSize: 11, color: AppColors.faint)),
          ])),
          // ② 有效期（仅临时类型）
          if (kind == TokenKind.temp)
            DlgField('有效期（自保存时刻起算）', Row(children: [
              for (final (lb, secs) in ttlOptions)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: _SegBtn(lb, on: ttlSecs == secs,
                      onTap: () => setD(() => ttlSecs = secs)),
                ),
            ])),
          // ③ 确认模式
          DlgField('确认模式（管线第 11 步 · 超时默认拒）', Row(children: [
            for (final (lb, m) in const [
              ('auto', ConfirmMode.auto),
              ('per-job', ConfirmMode.perJob),
              ('per-op', ConfirmMode.perOp),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: _SegBtn(lb, on: confirm == m, onTap: () => setD(() => confirm = m)),
              ),
          ])),
          // ④ 配额上限
          DlgField('配额上限（下限 = 已用量 $usedQuota）', Row(children: [
            Expanded(
              child: Slider(
                value: quota.toDouble().clamp(usedQuota.toDouble(), 4096),
                min: usedQuota.toDouble(),
                max: 4096,
                divisions: 64,
                label: quota.toString(),
                onChanged: (v) => setD(() => quota = v.round()),
                activeColor: AppColors.accent,
              ),
            ),
            SizedBox(width: 50, child: Text('$quota', style: mono(13, color: AppColors.accent))),
          ])),
          const SizedBox(height: 4),
          Text('超限即 QUO-001 拒绝并回滚', style: TextStyle(fontSize: 11, color: AppColors.faint)),
          // ⑤ 两级撤销入口（FR-B5）
          if (onRevokeSubject != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: onColor(AppColors.danger, .08),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(children: [
                LineIcon('trash', size: 14, color: AppColors.danger),
                const SizedBox(width: 8),
                Expanded(child: Text('撤销该对端全部口令',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.danger))),
                ActButton('撤销', kind: 'danger', onTap: () async {
                  // FR-B5 二次确认
                  final ok = await _showRevokeSubjectConfirm(ctx, peerLabel);
                  if (ok == true) {
                    await onRevokeSubject();
                    if (ctx.mounted) Navigator.pop(ctx, null);
                  }
                }),
              ]),
            ),
          ],
          const SizedBox(height: 16),
          DlgActs(
            onCancel: () => Navigator.pop(ctx),
            okLabel: '保存',
            onOk: () => Navigator.pop(ctx, TokenSettingsResult(
              kind: kind,
              ttlSecs: ttlSecs,
              confirm: confirm,
              quota: quota,
            )),
          ),
        ],
      ),
    ),
  );
  return res;
}

// ---------- FR-B5：单口令撤销确认 ----------

/// 单口令撤销确认（FR-B5 jti 级 AUTH-005）。
///
/// 仅撤销该枚口令（不推世代），关闭其关联会话，写审计 REVOKE_JTI。
Future<bool> showRevokeTokenConfirm(
  BuildContext context, {
  required String tokenLabel,
}) async {
  final res = await showAppDialog<bool>(
    context,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DlgHead('撤销口令',
            desc: '撤销 $tokenLabel：仅撤销该枚口令，不推进世代（不影响同主体其他口令）。',
            deny: '撤销不可恢复：关联会话立即关闭，对端需重新获取口令才能连接。'),
        DlgActs(
          onCancel: () => Navigator.pop(ctx, false),
          okLabel: '确认撤销',
          onOk: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
  return res ?? false;
}

// ---------- FR-B5：按主体撤销全部口令二次确认 ----------

/// 按主体撤销全部口令二次确认（FR-B5 per-subject AUTH-004）。
///
/// 展示 gen → gen+1 与"其他主体不受影响"说明，
/// 执行后该主体全部活跃口令失效、gen+1、产生撤销传播波。
Future<bool> _showRevokeSubjectConfirm(
  BuildContext context,
  String peerLabel,
) async {
  final res = await showAppDialog<bool>(
    context,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DlgHead('撤销该对端全部口令',
            desc: '对端：$peerLabel\n\n该操作将推进该主体的撤销世代（gen → gen+1），使其全部活跃口令即刻失效，关联会话立即关闭。',
            deny: '二次确认：此操作不可撤销。其他主体的口令与会话不受影响（per-subject 独立世代）。在线通知倒计时 ≤ 10s，权威判定在管线第 5/6 步。'),
        DlgActs(
          onCancel: () => Navigator.pop(ctx, false),
          okLabel: '确认全部撤销',
          onOk: () => Navigator.pop(ctx, true),
        ),
      ],
    ),
  );
  return res ?? false;
}

// ---------- 设置结果 ----------

/// 口令设置对话框返回结果（FR-B4）。
/// 调用方逐项比对 current → result 差异，仅变更项写审计。
class TokenSettingsResult {
  final TokenKind kind;
  final int ttlSecs;
  final ConfirmMode confirm;
  final int quota;

  TokenSettingsResult({
    required this.kind,
    required this.ttlSecs,
    required this.confirm,
    required this.quota,
  });
}

// ---------- 通用分段按钮 ----------

class _SegBtn extends StatelessWidget {
  final String label;
  final bool on;
  final VoidCallback onTap;
  const _SegBtn(this.label, {required this.on, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: on ? AppColors.accentBg : AppColors.panel2,
            border: Border.all(color: on ? AppColors.accent : AppColors.line2),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(label, style: TextStyle(
            fontSize: 11.5,
            fontWeight: on ? FontWeight.w700 : FontWeight.w500,
            color: on ? AppColors.accent : AppColors.dim,
          )),
        ),
      ),
    );
  }
}
