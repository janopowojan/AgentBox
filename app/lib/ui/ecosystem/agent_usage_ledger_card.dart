// AgentBox Layer-1 跨 Agent 持久化用量统计卡片与独立弹层（上游扩展缝）。
// 数据来源：`GET /dsh-go/v1/ecosystem/usage-stats?days=30`（全部来自无侵入被动遥测账本）。
import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../feel/feel.dart';
import '../../l10n/l10n.dart';
import '../../state/agent_backend_state.dart';
import '../chat/agent/agent_mark.dart';
import '../chat/agent/agent_usage_sheet.dart' show agentMoney;
import '../chat/run_info.dart' show speedFigure;
import '../chat/usage_sheet.dart' show UsageBar, UsageFigure, formatPercent, formatTokens;
import '../common/app_dialog.dart';
import '../common/app_sheet.dart';
import '../common/segmented_pill.dart';
import '../common/sheet_title_bar.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// 拉取当前活动 Host 上的跨 Agent 持久化用量统计账本（近 30 天 + 全量累计）。
final agentUsageStatsProvider = FutureProvider.autoDispose<AgentUsageStatsSnapshot?>((ref) async {
  final connection = ref.watch(agentBackendsConnectionProvider);
  if (connection == null) return null;
  try {
    return await connection.client.getAgentUsageStats(days: 30);
  } on DshRemoteException catch (e) {
    if (e.code == 'not-found' || e.code == 'agentbox-ops/unsupported') return null;
    rethrow;
  }
});

enum _UsagePeriod { today, last7d, allTime }

String _friendlyBackendLabel(String backendId, List<AgentBackendInfo>? backends) {
  final found = backends?.where((b) => b.id == backendId).firstOrNull?.label;
  if (found != null && found.isNotEmpty) return found;
  return switch (backendId) {
    'acp:agy' => 'Antigravity',
    'acp:mcode' => 'MiniMax Code',
    'acp:dsh' => 'DeepSeek Harness',
    'acp:pi' => 'Pi Agent',
    'claude' => 'Claude Code',
    'codex' => 'Codex',
    _ => backendId.replaceFirst('acp:', ''),
  };
}

String _formatCostMap(Map<String, double> cost) {
  if (cost.isEmpty) return '';
  return [
    for (final e in cost.entries)
      if (e.value > 0) agentMoney((amount: e.value, currency: e.key)),
  ].join(' + ');
}

/// 独立打开「全 Agent 用量统计」底部弹层（供 AgentsPage 等入口调用）。
Future<void> showAgentUsageLedgerSheet(BuildContext context) => showAppSheet<void>(
  context,
  isScrollControlled: true,
  builder: (sheet) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SheetTitleBar(sheet.l10n.agentsUsageStatsTitle),
          AgentUsageLedgerCard(inset: SheetTitleBar.inset, showSectionHeader: false),
        ],
      ),
    ),
  ),
);

/// 展示跨 Agent 累计用量统计卡片（可嵌入 `AgentUsageBody` 或独立弹层）。
class AgentUsageLedgerCard extends ConsumerStatefulWidget {
  const AgentUsageLedgerCard({
    super.key,
    required this.inset,
    this.showSectionHeader = true,
  });

  final double inset;
  final bool showSectionHeader;

  @override
  ConsumerState<AgentUsageLedgerCard> createState() => _AgentUsageLedgerCardState();
}

class _AgentUsageLedgerCardState extends ConsumerState<AgentUsageLedgerCard> {
  var _period = _UsagePeriod.today;
  var _resetting = false;

  Future<void> _refresh() async {
    Feel.tick();
    ref.invalidate(agentUsageStatsProvider);
  }

  Future<void> _confirmReset() async {
    final l10n = context.l10n;
    final ok = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.agentUsageLedgerClearTitle),
        content: Text(l10n.agentUsageLedgerClearBody),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.commonCancel)),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: DshColors.of(dialog).danger,
              foregroundColor: DshColors.of(dialog).onDanger,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l10n.agentUsageLedgerCleared),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final connection = ref.read(agentBackendsConnectionProvider);
    if (connection == null) return;
    Feel.tick();
    setState(() => _resetting = true);
    try {
      await connection.client.resetAgentUsageStats();
      if (!mounted) return;
      ref.invalidate(agentUsageStatsProvider);
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(l10n.agentUsageLedgerClearFailed('$err'))));
      }
    } finally {
      if (mounted) setState(() => _resetting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final asyncStats = ref.watch(agentUsageStatsProvider);
    final backends = ref.watch(agentBackendsProvider.select((s) => s.value?.backends));
    final margin = EdgeInsets.symmetric(horizontal: widget.inset);

    return Column(
      key: const ValueKey('agent-usage-ledger-card'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.showSectionHeader)
          Padding(
            padding: EdgeInsets.fromLTRB(widget.inset + 4, 0, widget.inset, 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    l10n.agentUsageLedgerTitle,
                    style: theme.textTheme.labelMedium?.copyWith(color: dsh.textTertiary),
                  ),
                ),
                _TinyIconAction(
                  tooltip: l10n.agentUsageLedgerRefresh,
                  icon: AppIcons.refresh,
                  onTap: _refresh,
                ),
                _TinyIconAction(
                  tooltip: l10n.agentUsageLedgerClearTooltip,
                  icon: AppIcons.delete,
                  onTap: _resetting ? null : () => unawaited(_confirmReset()),
                ),
              ],
            ),
          ),
        SheetGroup(
          margin: margin,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
              child: asyncStats.when(
                loading: () => Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2, color: scheme.primary),
                      ),
                      const SizedBox(width: 10),
                      Text(l10n.agentUsageLedgerLoading, style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary)),
                    ],
                  ),
                ),
                error: (err, _) => Row(
                  children: [
                    Expanded(
                      child: Text(
                        l10n.agentUsageLedgerLoadFailed('$err'),
                        style: theme.textTheme.bodySmall?.copyWith(color: dsh.danger),
                      ),
                    ),
                    TextButton(onPressed: _refresh, child: Text(l10n.commonRetry)),
                  ],
                ),
                data: (stats) {
                  if (stats == null) {
                    return Text(
                      l10n.agentUsageLedgerUnavailable,
                      style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                    );
                  }
                  final (bucket, agentRows) = switch (_period) {
                    _UsagePeriod.today => (stats.today, stats.byBackendToday),
                    _UsagePeriod.last7d => (stats.last7d, stats.byBackend7d),
                    _UsagePeriod.allTime => (stats.allTime, stats.byBackendAll),
                  };
                  final speed = speedFigure(bucket.tokensPerSec);
                  final costText = _formatCostMap(bucket.cost);
                  final notes = [
                    l10n.agentUsageLedgerTurns(bucket.turns),
                    l10n.agentUsageLedgerSteps(bucket.steps),
                    if (bucket.changedFiles > 0) l10n.agentUsageLedgerChangedFiles(bucket.changedFiles),
                    if (bucket.cacheHitRate case final rate?) l10n.agentUsageLedgerCacheHit(formatPercent(rate)),
                    if (bucket.reasoning > 0) l10n.agentUsageLedgerReasoning(formatTokens(bucket.reasoning)),
                    if (costText.isNotEmpty) l10n.agentUsageLedgerCost(costText),
                    if (bucket.estimatedTurns > 0 && bucket.exactTurns == 0)
                      l10n.agentUsageLedgerLocalEstimate
                    else if (bucket.estimatedTurns > 0)
                      l10n.agentUsageLedgerEstimatedTurns(bucket.estimatedTurns),
                  ];
                  final maxAgentTokens = agentRows.fold<int>(
                    0,
                    (best, e) => e.bucket.total > best ? e.bucket.total : best,
                  );

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: SegmentedPill<_UsagePeriod>(
                              key: const ValueKey('usage-ledger-period'),
                              height: 34,
                              segments: [
                                PillSegment(_UsagePeriod.today, l10n.agentUsagePeriodToday),
                                PillSegment(_UsagePeriod.last7d, l10n.agentUsagePeriodLast7d),
                                PillSegment(_UsagePeriod.allTime, l10n.agentUsagePeriodAllTime),
                              ],
                              selected: _period,
                              onChanged: (next) {
                                Feel.tick();
                                setState(() => _period = next);
                              },
                            ),
                          ),
                          if (!widget.showSectionHeader) ...[
                            const SizedBox(width: 6),
                            _TinyIconAction(tooltip: l10n.agentUsageLedgerRefresh, icon: AppIcons.refresh, onTap: _refresh),
                            _TinyIconAction(
                              tooltip: l10n.agentUsageLedgerClearTooltip,
                              icon: AppIcons.delete,
                              onTap: _resetting ? null : () => unawaited(_confirmReset()),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 14),
                      if (bucket.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Text(
                            _period == _UsagePeriod.today
                                ? l10n.agentUsageTodayEmpty
                                : l10n.agentUsageEmpty,
                            style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
                          ),
                        )
                      else ...[
                        Row(
                          children: [
                            Expanded(child: _LedgerStat(label: l10n.agentUsageTotalTokens, value: formatTokens(bucket.total))),
                            Expanded(child: _LedgerStat(label: l10n.agentUsageTotalInput, value: formatTokens(bucket.billedInput))),
                            Expanded(child: _LedgerStat(label: l10n.agentUsageTotalOutput, value: formatTokens(bucket.output))),
                            Expanded(child: _LedgerStat(label: l10n.agentUsagePerSecond, value: speed ?? '—')),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Text(
                          notes.join(' · '),
                          style: AppType.tabular(theme.textTheme.bodySmall!.copyWith(color: dsh.textTertiary)),
                        ),
                        if (agentRows.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(
                            l10n.agentUsageByAgent,
                            style: theme.textTheme.labelMedium?.copyWith(color: dsh.textTertiary),
                          ),
                          const SizedBox(height: 8),
                          for (final (i, entry) in agentRows.indexed) ...[
                            if (i > 0) const SizedBox(height: 10),
                            _AgentBreakdownRow(
                              backendId: entry.key,
                              label: _friendlyBackendLabel(entry.key, backends),
                              bucket: entry.bucket,
                              fraction: maxAgentTokens > 0
                                  ? (entry.bucket.total / maxAgentTokens).clamp(0.0, 1.0)
                                  : 0.0,
                            ),
                          ],
                        ],
                        if (_period == _UsagePeriod.allTime && stats.byModel.isNotEmpty) ...[
                          const SizedBox(height: 14),
                          Text(
                            l10n.agentUsageTopModels,
                            style: theme.textTheme.labelMedium?.copyWith(color: dsh.textTertiary),
                          ),
                          const SizedBox(height: 6),
                          for (final entry in stats.byModel.take(5))
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 3),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      entry.model ?? entry.key,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Text(
                                    [
                                      formatTokens(entry.bucket.total),
                                      if (speedFigure(entry.bucket.tokensPerSec) case final sp?) '$sp t/s',
                                    ].join(' · '),
                                    style: AppType.tabular(
                                      theme.textTheme.bodySmall!.copyWith(color: dsh.textTertiary),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _LedgerStat extends StatelessWidget {
  const _LedgerStat({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: UsageFigure(
            value,
            style: theme.textTheme.titleLarge!.copyWith(fontSize: 19, height: 1.25, fontWeight: FontWeight.w500),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
        ),
      ],
    );
  }
}

class _AgentBreakdownRow extends StatelessWidget {
  const _AgentBreakdownRow({
    required this.backendId,
    required this.label,
    required this.bucket,
    required this.fraction,
  });

  final String backendId;
  final String label;
  final AgentUsageBucket bucket;
  final double fraction;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dsh = DshColors.of(context);
    final speed = speedFigure(bucket.tokensPerSec);
    final meta = [
      l10n.agentUsageRowTurns(bucket.turns),
      if (bucket.steps > 0) l10n.agentUsageRowSteps(bucket.steps),
      if (bucket.changedFiles > 0) l10n.agentUsageRowFiles(bucket.changedFiles),
      if (bucket.cacheHitRate case final rate?)
        l10n.agentUsageRowCacheRate(formatPercent(rate))
      else if (bucket.cacheRead > 0)
        l10n.agentUsageRowCacheTokens(formatTokens(bucket.cacheRead)),
      if (speed != null) '$speed t/s',
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            AgentMark(id: backendId, label: label, size: 22),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w500),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              formatTokens(bucket.total),
              style: AppType.tabular(theme.textTheme.bodyMedium!.copyWith(color: scheme.onSurface)),
            ),
          ],
        ),
        const SizedBox(height: 5),
        UsageBar(fraction: fraction, color: scheme.primary),
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            meta,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppType.tabular(theme.textTheme.labelSmall!.copyWith(color: dsh.textTertiary)),
          ),
        ],
      ],
    );
  }
}

class _TinyIconAction extends StatelessWidget {
  const _TinyIconAction({required this.tooltip, required this.icon, this.onTap});

  final String tooltip;
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final muted = DshColors.of(context).textTertiary;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onTap,
        customBorder: const CircleBorder(),
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: Icon(icon, size: 16, color: onTap == null ? muted.withValues(alpha: 0.4) : muted),
        ),
      ),
    );
  }
}
