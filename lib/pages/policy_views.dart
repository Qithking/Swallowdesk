/// 开关链 5 步 + 管线 12 步可视化 + 确认模式待裁决区 + 配额展示。
///
/// 需求依据：
/// - FR-C1 开关链可视化（P0）：5 步逐步点亮，失败步标注原因与错误码
/// - FR-C2 管线 12 步可视化（P0）：逐条点亮 12 步，每步含名称与错误码
/// - FR-C3 确认三模式（P0）：auto 免确认 / per-job / per-op
/// - FR-C4 确认超时（P0）：60s 超时默认拒 + 退款 + POL-011 票据已决
/// - FR-B6 待确认请求置顶（P0）：管线第 11 步等待人工裁决的请求
///
/// 组件清单：
/// - GateChainView：开关链 5 步竖向流水线
/// - PipelineStepsView：管线 12 步竖向流水线
/// - PendingTicketStrip：待确认票据置顶条（60s 倒计时 + 批准/拒绝）
/// - QuotaBar：配额用量条
library;

import 'dart:async';

import 'package:flutter/material.dart' hide Badge;

import '../data.dart';
import '../icons.dart';
import '../policy.dart';
import '../theme.dart';
import '../widgets.dart';

// ---------- FR-C1：开关链 5 步可视化 ----------

/// 开关链 5 步竖向流水线（FR-C1）。
///
/// 展示 L0 → 登记检查 → L1 → L2 → L3 逐步状态：
/// - idle（灰色圆点 + 灰色文字）
/// - pass（绿色圆点 + 正常文字）
/// - fail（红色圆点 + 红色文字 + 错误码标注）
///
/// [result] 传入开关链判定结果（null = 未执行）。
class GateChainView extends StatelessWidget {
  final GateResult? result;

  const GateChainView({super.key, this.result});

  @override
  Widget build(BuildContext context) {
    final steps = PolicyEngine.gateSteps;
    final failStep = (result != null && !result!.passed) ? result!.step : 0;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.panel2,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            LineIcon('shield', size: 13, color: AppColors.dim),
            const SizedBox(width: 6),
            Text('开关链 5 步', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.dim)),
            const Spacer(),
            if (result != null)
              Badge(
                result!.passed ? '放行' : '拒绝',
                kind: result!.passed ? 'ok' : 'danger',
              ),
          ]),
          const SizedBox(height: 8),
          for (var i = 0; i < steps.length; i++)
            _gateStepRow(i + 1, steps[i].$1, steps[i].$2, i + 1 <= (result?.step ?? 0), i + 1 == failStep),
        ],
      ),
    );
  }

  Widget _gateStepRow(int n, String title, String code, bool reached, bool failed) {
    final color = failed ? AppColors.danger : (reached ? AppColors.ok : AppColors.faint);
    final icon = failed ? Icons.close : (reached ? Icons.check : Icons.circle_outlined);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        // 连线 + 圆点
        SizedBox(width: 16, child: Stack(alignment: Alignment.center, children: [
          if (n > 1) Container(width: 1, height: 24, color: reached ? AppColors.ok.withValues(alpha: .3) : AppColors.line),
          Icon(icon, size: 10, color: color),
        ])),
        const SizedBox(width: 8),
        Text('$n', style: mono(10, color: color, w: FontWeight.w700)),
        const SizedBox(width: 6),
        Expanded(child: Text(title, style: TextStyle(fontSize: 11, color: reached ? AppColors.fg : AppColors.faint))),
        if (failed && result?.errorCode != null) ...[
          Text(result!.errorCode!, style: mono(10, color: AppColors.danger)),
        ] else ...[
          Text(code, style: mono(9, color: AppColors.faint)),
        ],
      ]),
    );
  }
}

// ---------- FR-C2：管线 12 步可视化 ----------

/// 管线 12 步竖向流水线（FR-C2）。
///
/// 展示解码 → 验签 → ... → 审计放行 12 步状态。
/// [failStep] > 0 表示在第 N 步失败；[passStep] > 0 表示已执行到第 N 步。
class PipelineStepsView extends StatelessWidget {
  final int failStep;   // 0 = 无失败
  final int passStep;   // 0 = 未执行；>0 = 已执行到该步（含）
  final String? failCode;
  final String? failReason;

  const PipelineStepsView({
    super.key,
    this.failStep = 0,
    this.passStep = 0,
    this.failCode,
    this.failReason,
  });

  @override
  Widget build(BuildContext context) {
    final steps = PolicyEngine.pipelineSteps;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.panel2,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            LineIcon('list', size: 13, color: AppColors.dim),
            const SizedBox(width: 6),
            Text('令牌校验管线 12 步', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.dim)),
            const Spacer(),
            if (failStep > 0)
              const Badge('失败', kind: 'danger')
            else if (passStep >= 12)
              const Badge('放行', kind: 'ok')
            else if (passStep > 0)
              const Badge('执行中', kind: 'relay'),
          ]),
          if (failStep > 0 && failReason != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: onColor(AppColors.danger, .08),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text('$failReason${failCode != null ? "（$failCode）" : ""}',
                  style: TextStyle(fontSize: 11, color: AppColors.danger)),
            ),
          ],
          const SizedBox(height: 8),
          for (var i = 0; i < steps.length; i++)
            _pipeStepRow(i + 1, steps[i].$1, steps[i].$2, i + 1 <= passStep, i + 1 == failStep),
        ],
      ),
    );
  }

  Widget _pipeStepRow(int n, String title, String code, bool reached, bool failed) {
    final color = failed ? AppColors.danger : (reached ? AppColors.ok : AppColors.faint);
    final icon = failed ? Icons.close : (reached ? Icons.check : Icons.circle_outlined);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        SizedBox(width: 16, child: Icon(icon, size: 9, color: color)),
        const SizedBox(width: 6),
        SizedBox(width: 18, child: Text('${n.toString().padLeft(2, '0')}', style: mono(9, color: color))),
        const SizedBox(width: 6),
        Expanded(child: Text(title, style: TextStyle(fontSize: 11, color: reached ? AppColors.fg : AppColors.faint))),
        Text(code, style: mono(9, color: failed ? AppColors.danger : AppColors.faint)),
      ]),
    );
  }
}

// ---------- FR-B6 / FR-C4：待确认票据置顶条 ----------

/// 待确认票据置顶条（FR-B6）。
///
/// 管线第 11 步等待人工裁决的请求：
/// - 请求方 / op / 资源描述 / 确认模式徽章 / 60s 倒计时
/// - 批准 / 拒绝操作钮
///
/// [ticket] 票据信息；[onResolve] 批准/拒绝回调（approve=true/false）。
class PendingTicketStrip extends StatefulWidget {
  final String ticketId;
  final String peer;
  final String op;
  final String resource;
  final String confirmMode; // auto / per-job / per-op
  final int createdAt;      // 创建时间（毫秒）
  final void Function(bool approve) onResolve;

  const PendingTicketStrip({
    super.key,
    required this.ticketId,
    required this.peer,
    required this.op,
    required this.resource,
    required this.confirmMode,
    required this.createdAt,
    required this.onResolve,
  });

  @override
  State<PendingTicketStrip> createState() => _PendingTicketStripState();
}

class _PendingTicketStripState extends State<PendingTicketStrip> {
  late final Timer _t;
  int _remaining = 60;

  @override
  void initState() {
    super.initState();
    _updateRemaining();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      _updateRemaining();
      if (_remaining <= 0) {
        _t.cancel();
        // 超时默认拒（FR-C4）
        widget.onResolve(false);
      }
    });
  }

  void _updateRemaining() {
    final elapsed = (DateTime.now().millisecondsSinceEpoch - widget.createdAt) ~/ 1000;
    setState(() => _remaining = (PolicyEngine.confirmTimeoutSecs - elapsed).clamp(0, PolicyEngine.confirmTimeoutSecs));
  }

  @override
  void dispose() {
    _t.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final urgent = _remaining <= 15;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: urgent ? onColor(AppColors.warn, .08) : AppColors.accentBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: urgent ? AppColors.warn : AppColors.accent, width: 1.2),
      ),
      child: Row(children: [
        // 倒计时环
        SizedBox(
          width: 36, height: 36,
          child: Stack(alignment: Alignment.center, children: [
            SizedBox(
              width: 36, height: 36,
              child: CircularProgressIndicator(
                value: _remaining / PolicyEngine.confirmTimeoutSecs,
                strokeWidth: 3,
                backgroundColor: AppColors.line,
                valueColor: AlwaysStoppedAnimation(urgent ? AppColors.warn : AppColors.accent),
              ),
            ),
            Text('${_remaining}s', style: mono(10, color: urgent ? AppColors.warn : AppColors.accent, w: FontWeight.w700)),
          ]),
        ),
        const SizedBox(width: 12),
        // 请求详情
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Badge(widget.confirmMode, kind: 'relay'),
            const SizedBox(width: 6),
            Text('待确认 · ${widget.peer}', style: TextStyle(fontSize: 11, color: AppColors.dim)),
          ]),
          const SizedBox(height: 3),
          Text('${widget.op} → ${widget.resource}', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
              maxLines: 1, overflow: TextOverflow.ellipsis),
        ])),
        const SizedBox(width: 10),
        // 拒绝 / 批准
        ActButton('拒绝', kind: 'danger', onTap: () { _t.cancel(); widget.onResolve(false); }),
        const SizedBox(width: 8),
        ActButton('批准', kind: 'blue', onTap: () { _t.cancel(); widget.onResolve(true); }),
      ]),
    );
  }
}

// ---------- 配额展示 ----------

/// 配额用量条（FR-B3 / FR-B4）。
///
/// [used] 已用量 / [total] 上限；total=0 表示无配额限制（不渲染条）。
class QuotaBar extends StatelessWidget {
  final int used;
  final int total;
  final String unit; // "页" / "次" / "MB"

  const QuotaBar({super.key, required this.used, required this.total, required this.unit});

  @override
  Widget build(BuildContext context) {
    if (total == 0) {
      return Text('无配额限制', style: TextStyle(fontSize: 11, color: AppColors.faint));
    }
    final pct = (used * 100 ~/ total).clamp(0, 100);
    final warn = pct >= 80;
    return Row(children: [
      Expanded(child: MiniBar(pct, warn: warn)),
      const SizedBox(width: 6),
      Text('$used / $total $unit', style: mono(10, color: warn ? AppColors.warn : AppColors.dim)),
    ]);
  }
}

// ---------- 确认模式徽章 ----------

/// 确认模式徽章（FR-C3）。
Widget confirmModeBadge(ConfirmMode mode) {
  final (label, kind) = switch (mode) {
    ConfirmMode.auto => ('auto · 免确认', 'ok'),
    ConfirmMode.perJob => ('per-job · 逐任务', 'relay'),
    ConfirmMode.perOp => ('per-op · 逐次', 'purple'),
  };
  return Badge(label, kind: kind);
}
