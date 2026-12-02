import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/check_d_design.dart';
import '../../../shared/widgets/mascot.dart';
import '../../agent/presentation/agent_page.dart';
import '../../courses/presentation/schedule_template_page.dart';
import '../../courses/presentation/semester_settings_page.dart';
import '../../tags/presentation/tags_page.dart';
import 'account_sync_page.dart';
import 'appearance_settings_page.dart';
import 'reminder_settings_page.dart';

class MyPage extends StatelessWidget {
  const MyPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('我的')),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final desktop = constraints.maxWidth >= 900;
          return ListView(
            padding: EdgeInsets.fromLTRB(
              desktop ? 28 : 16,
              desktop ? 18 : 8,
              desktop ? 28 : 16,
              32,
            ),
            children: [
              const _MyProfileHero(),
              SizedBox(height: desktop ? 24 : 20),
              _MySettings(desktop: desktop, onOpen: _open),
            ],
          );
        },
      ),
    );
  }

  void _open(BuildContext context, Widget page) {
    Navigator.of(
      context,
    ).push<void>(checkDPageRoute<void>(builder: (_) => page));
  }
}

class _MyProfileHero extends StatelessWidget {
  const _MyProfileHero();

  @override
  Widget build(BuildContext context) => CheckDSurface(
    level: CheckDSurfaceLevel.glassSoft,
    radius: BorderRadius.circular(24),
    color: AppColors.surfaceSoft,
    padding: const EdgeInsets.fromLTRB(18, 14, 16, 14),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 560;
        return Row(
          children: [
            const CheckDSheep(
              state: SheepState.idle,
              size: MascotSize.hero,
              framed: false,
              compact: true,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '我的小羊',
                    style: Theme.of(
                      context,
                    ).textTheme.titleLarge?.copyWith(fontSize: wide ? 22 : 20),
                  ),
                  const SizedBox(height: 5),
                  Text('把每一天过成自己的节奏', style: TextStyle(color: AppColors.muted)),
                  if (wide) ...[
                    const SizedBox(height: 9),
                    Text(
                      '记录每一步，也给自己留一点温柔。',
                      style: TextStyle(
                        color: AppColors.primaryStrong,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}

class _MySettings extends StatelessWidget {
  const _MySettings({required this.desktop, required this.onOpen});

  final bool desktop;
  final void Function(BuildContext, Widget) onOpen;

  @override
  Widget build(BuildContext context) {
    final gap = desktop ? 18.0 : 14.0;
    final sections = [
      _MySection(
        title: '时间与课程',
        tone: AppColors.blueMist,
        stretch: desktop,
        children: [
          _MyTile(
            icon: CheckDIconType.schedule,
            color: AppColors.accentBlue,
            title: '作息模板',
            subtitle: '管理每日课程时间段',
            onTap: () => onOpen(context, const ScheduleTemplatePage()),
          ),
          _MyTile(
            icon: CheckDIconType.semester,
            color: AppColors.accentBlue,
            title: '学期与课程设置',
            subtitle: '管理课程安排与学期计划',
            onTap: () => onOpen(context, const SemesterSettingsPage()),
          ),
        ],
      ),
      _MySection(
        title: '事项与分类',
        tone: AppColors.lavender,
        stretch: desktop,
        children: [
          _MyTile(
            icon: CheckDIconType.tag,
            color: AppColors.accentLavender,
            title: '标签管理',
            subtitle: '编辑事项颜色与分类',
            onTap: () => onOpen(context, const TagsPage()),
          ),
        ],
      ),
      _MySection(
        title: '提醒与通知',
        tone: AppColors.blush,
        stretch: desktop,
        children: [
          _MyTile(
            icon: CheckDIconType.reminder,
            color: AppColors.primaryStrong,
            title: '提醒设置',
            subtitle: '课程与事项提醒、通知权限',
            onTap: () => onOpen(context, const ReminderSettingsPage()),
          ),
        ],
      ),
      _MySection(
        title: '外观与小羊',
        tone: AppColors.lavender,
        stretch: desktop,
        children: [
          _MyTile(
            icon: CheckDIconType.appearance,
            color: AppColors.accentLavender,
            title: '外观设置',
            subtitle: '更换皮肤与应用图标',
            onTap: () => onOpen(context, const AppearanceSettingsPage()),
          ),
        ],
      ),
      _MySection(
        title: '数据',
        tone: AppColors.mint,
        children: [
          _MyTile(
            icon: CheckDIconType.backup,
            color: AppColors.accentMint,
            title: '账号与同步',
            subtitle: '查看云同步状态与本机数据',
            onTap: () => onOpen(context, const AccountSyncPage()),
          ),
        ],
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _MySection(
          title: '智能体',
          tone: AppColors.blueMist,
          children: [
            _MyTile(
              icon: CheckDIconType.insight,
              color: AppColors.primaryStrong,
              title: 'CheckD 智能体',
              subtitle: '聊目标、读课表、调整任务与日程',
              onTap: () => onOpen(context, const AgentPage()),
            ),
          ],
        ),
        if (desktop)
          for (var index = 0; index < sections.length - 1; index += 2) ...[
            SizedBox(height: gap),
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: sections[index]),
                  SizedBox(width: gap),
                  Expanded(child: sections[index + 1]),
                ],
              ),
            ),
          ],
        if (desktop) ...[
          SizedBox(height: gap),
          Row(
            children: [
              Expanded(child: sections.last),
              SizedBox(width: gap),
              const Spacer(),
            ],
          ),
        ] else
          for (final section in sections) ...[SizedBox(height: gap), section],
      ],
    );
  }
}

class _MySection extends StatelessWidget {
  const _MySection({
    required this.title,
    required this.tone,
    required this.children,
    this.stretch = false,
  });

  final String title;
  final Color tone;
  final List<Widget> children;
  final bool stretch;

  @override
  Widget build(BuildContext context) {
    final card = CheckDSurface(
      level: CheckDSurfaceLevel.raised,
      radius: BorderRadius.circular(20),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(children: _separatedChildren()),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 8),
            child: Text(
              title,
              style: Theme.of(
                context,
              ).textTheme.titleMedium?.copyWith(fontSize: 16),
            ),
          ),
          if (stretch) Expanded(child: card) else card,
        ],
      ),
    );
  }

  List<Widget> _separatedChildren() {
    final result = <Widget>[];
    for (var index = 0; index < children.length; index++) {
      if (index > 0) {
        result.add(
          Padding(
            padding: const EdgeInsets.only(left: 64),
            child: Divider(
              height: 1,
              thickness: .5,
              color: tone.withValues(alpha: .5),
            ),
          ),
        );
      }
      result.add(children[index]);
    }
    return result;
  }
}

class _MyTile extends StatelessWidget {
  const _MyTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final CheckDIconType icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => CheckDHoverLift(
    radius: BorderRadius.circular(16),
    child: CheckDPressable(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        child: Row(
          children: [
            CheckDIcon(icon, size: 19, color: color, backing: true),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.muted, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            CheckDIcon(
              CheckDIconType.forward,
              size: 19,
              color: AppColors.muted,
            ),
          ],
        ),
      ),
    ),
  );
}
