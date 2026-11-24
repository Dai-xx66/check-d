import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/check_d_design.dart';
import '../../tasks/domain/task_models.dart' show formatDuration;
import '../application/agent_providers.dart';
import '../domain/agent_behavior.dart';

class AgentBehaviorCard extends ConsumerWidget {
  const AgentBehaviorCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(agentBehaviorSummaryProvider);
    final textTheme = Theme.of(context).textTheme;
    return CheckDSurface(
      level: CheckDSurfaceLevel.glassSoft,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text('学习行为摘要', style: TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          DefaultTextStyle.merge(
            style: textTheme.bodySmall?.copyWith(
              color: AppColors.muted,
              height: 1.55,
            ),
            child: summary.when(
              skipLoadingOnReload: false,
              skipLoadingOnRefresh: false,
              data: (value) => _Overview(summary: value),
              loading: () => const Text('正在读取本机记录…'),
              error: (_, _) => Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  const Text('暂时无法读取本机记录。'),
                  TextButton(
                    onPressed: () =>
                        ref.invalidate(agentBehaviorSummaryProvider),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Overview extends StatelessWidget {
  const _Overview({required this.summary});

  final AgentBehaviorSummary summary;

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('M月d日');
    const beijingOffset = Duration(hours: 8);
    final from = date.format(summary.from.toUtc().add(beijingOffset));
    final through = date.format(summary.through.toUtc().add(beijingOffset));
    final confidence = switch (summary.confidence) {
      AgentBehaviorConfidence.unknown => '未知',
      AgentBehaviorConfidence.low => '低',
      AgentBehaviorConfidence.medium => '中',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('本机记录 $from–$through · ${summary.sampleCount} 条样本'),
        const SizedBox(height: 4),
        Wrap(
          spacing: 12,
          runSpacing: 2,
          children: [
            Text('专注 ${summary.focusSampleCount} 次'),
            Text('完成 ${summary.completedCount} 次'),
            Text('改期 ${summary.rescheduleCount} 次'),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 12,
          runSpacing: 2,
          children: [
            Text(_estimateLabel(summary.durationEstimateMinutes)),
            Text('参考度 $confidence'),
          ],
        ),
        if (summary.sampleCount > 0)
          Material(
            color: Colors.transparent,
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              childrenPadding: const EdgeInsets.only(bottom: 6),
              shape: const Border(),
              collapsedShape: const Border(),
              title: const Text('时段与类型', style: TextStyle(fontSize: 14)),
              expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('按计时开始时间归类的专注时长占比'),
                for (final slot in AgentBehaviorSlot.values)
                  _BehaviorDetail(
                    title: _slotLabel(slot),
                    stats: summary.slots[slot],
                    share: _scoreLabel(summary.slotScores[slot]),
                  ),
                const SizedBox(height: 8),
                const Text('按事项类型'),
                for (final category in AgentBehaviorCategory.values)
                  _BehaviorDetail(
                    title: _categoryLabel(category),
                    stats: summary.categories[category],
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class _BehaviorDetail extends StatelessWidget {
  const _BehaviorDetail({required this.title, required this.stats, this.share});

  final String title;
  final AgentBehaviorStats? stats;
  final String? share;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
            if (share != null) Text(share!),
          ],
        ),
        Text(
          '计时 ${formatDuration(stats?.focusSeconds ?? 0)}'
          ' · 专注 ${stats?.focusSamples ?? 0} 次'
          ' · 完成 ${stats?.completionCount ?? 0} 次'
          ' · 改期 ${stats?.rescheduleCount ?? 0} 次',
        ),
        if ((stats?.focusSamples ?? 0) > 0)
          Text(_estimateLabel(stats?.durationEstimateMinutes)),
      ],
    ),
  );
}

String _estimateLabel(double? minutes) => minutes == null
    ? '单次专注时长未知'
    : '单次专注约 ${NumberFormat('0.#').format(minutes)} 分钟';

String _scoreLabel(double? score) =>
    score == null ? '未知' : NumberFormat('0.#%').format(score);

String _slotLabel(AgentBehaviorSlot slot) => switch (slot) {
  AgentBehaviorSlot.night => '凌晨 00:00–06:00',
  AgentBehaviorSlot.morning => '上午 06:00–12:00',
  AgentBehaviorSlot.afternoon => '下午 12:00–18:00',
  AgentBehaviorSlot.evening => '晚上 18:00–24:00',
};

String _categoryLabel(AgentBehaviorCategory category) => switch (category) {
  AgentBehaviorCategory.recurring => '周期任务',
  AgentBehaviorCategory.oneTime => '单次事项',
  AgentBehaviorCategory.adHoc => '临时计时',
};
