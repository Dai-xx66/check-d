import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../app/app_providers.dart';
import '../../auth/presentation/auth_controller.dart';
import '../data/agent_gateway.dart';
import '../data/agent_preference_rpc.dart';
import '../data/agent_repository.dart';
import '../domain/agent_behavior.dart';
import '../domain/agent_models.dart';
import '../domain/agent_preferences.dart';
import 'school_term_evidence.dart';
import 'school_timetable_import.dart';

final _studyTitle = RegExp(
  r'学习|自习|网课|复习|预习|练习|阅读|作业|备考|背诵|背词|单词|词汇|刷题|\b(study|reading|practice|coursework|revision|vocabulary)\b',
  caseSensitive: false,
);
final _commitment = RegExp(
  r'预约|会议|面试|开会|就诊|约会|\b(appointment|meeting|interview)\b',
  caseSensitive: false,
);
final _noFixedTime = RegExp(
  r'(不需要|没有|不用|不必|不)固定|no fixed (time|clock)',
  caseSensitive: false,
);
final _delegatedTiming = RegExp(
  r'(按|在|用|找|挑|选|排)[^，。；\n]{0,8}(空档|空闲|闲暇)|(空档|空闲|闲暇)(时间|时段|内|里|中)|'
  r'灵活(安排|排|选)|由(你|助手|系统)(来)?(安排|选|定)|不固定|free time|free slots?|flexible|no fixed (time|clock)',
  caseSensitive: false,
);
final _pinnedTiming = RegExp(
  r'固定|准时|原定|保持原|预约|会议|面试|就诊|(不要|禁止|别|不能|不许).{0,6}(灵活|选时|调整|空档)|'
  r'上午|下午|晚上|凌晨|中午|早上|早晨|晚饭|午饭|下课后|'
  r'\d{1,2}\s*[:：]\s*\d{2}|(\d{1,2}|[零一二三四五六七八九十两]{1,3})\s*[点时](?!间|长)|'
  r'\d{1,2}\s*[ap]\.?m\.?\b|\b(fixed|appointment|meeting|interview|morning|afternoon|evening)\b',
  caseSensitive: false,
);

bool _copiesFreeWindow(Map<String, Object?> data, Object? availability) {
  final start = data['startMinute'],
      end = data['endMinute'],
      duration = data['durationMinutes'];
  if (availability is! List ||
      start is! int ||
      end is! int ||
      duration is! int ||
      duration <= 0 ||
      end - start <= duration) {
    return false;
  }
  final earliest = data['earliestStartMinute'],
      latest = data['latestEndMinute'];
  if ((earliest != null && (earliest is! int || start < earliest)) ||
      (latest != null && (latest is! int || start + duration > latest))) {
    return false;
  }
  return availability.whereType<Map>().any(
    (day) =>
        day['date'] == data['date'] &&
        day['status'] == 'available' &&
        day['windows'] is List &&
        (day['windows'] as List).any(
          (window) =>
              window is List &&
              window.length == 2 &&
              window[0] == start &&
              window[1] == end,
        ),
  );
}

final agentAuthEventsProvider = StreamProvider<String?>((ref) async* {
  final client = ref.watch(supabaseClientProvider);
  yield client?.auth.currentUser?.id;
  if (client != null) {
    yield* client.auth.onAuthStateChange.map((event) => event.session?.user.id);
  }
});

final agentOwnerProvider = Provider<String>((ref) {
  final auth = ref.watch(authControllerProvider);
  if (auth.status == AuthStatus.offline) return 'offline-user';
  final session = ref.watch(agentAuthEventsProvider);
  final current = ref.watch(supabaseClientProvider)?.auth.currentUser?.id;
  return (session.hasValue ? session.value : current) ?? 'offline-user';
});

final agentOwnerGuardProvider = Provider<bool Function(String)>((ref) {
  return (owner) {
    if (owner != ref.read(agentOwnerProvider)) return false;
    final offline =
        ref.read(authControllerProvider).status == AuthStatus.offline;
    final client = ref.read(supabaseClientProvider);
    final actual = offline
        ? 'offline-user'
        : client?.auth.currentUser?.id ?? 'offline-user';
    return owner == actual;
  };
});

final agentRepositoryProvider = Provider<AgentRepository>((ref) {
  final owner = ref.watch(agentOwnerProvider);
  final guard = ref.watch(agentOwnerGuardProvider);
  return AgentRepository(
    database: ref.watch(appDatabaseProvider),
    userId: owner,
    isCurrentOwner: () => guard(owner),
  );
});

final agentWorkspaceProvider = StreamProvider<AgentWorkspace>(
  (ref) => ref.watch(agentRepositoryProvider).watchWorkspace(),
);

final agentPreferenceProfileProvider = StreamProvider<AgentPreferenceProfile?>(
  (ref) => ref.watch(agentRepositoryProvider).watchPreferences(),
);

final agentPreferenceRpcProvider = Provider<AgentPreferenceRpc?>((ref) {
  const enabled = bool.fromEnvironment('CHECKD_STAGE04_PREFERENCE_RPC');
  if (!enabled ||
      ref.watch(authControllerProvider).status != AuthStatus.authenticated) {
    return null;
  }
  final client = ref.watch(supabaseClientProvider);
  final owner = ref.watch(agentOwnerProvider);
  if (client == null || client.auth.currentSession?.user.id != owner) {
    return null;
  }
  final guard = ref.watch(agentOwnerGuardProvider);
  return AgentPreferenceRpc.supabase(
    client: client,
    ownerId: owner,
    isCurrentOwner: () => guard(owner),
  );
});

final agentCloudPreferenceProvider =
    AsyncNotifierProvider.autoDispose<
      AgentCloudPreferences,
      AgentPreferenceSnapshot
    >(AgentCloudPreferences.new);

class AgentCloudPreferences extends AsyncNotifier<AgentPreferenceSnapshot> {
  @override
  Future<AgentPreferenceSnapshot> build() async {
    final rpc = ref.watch(agentPreferenceRpcProvider);
    if (rpc == null) {
      throw const AgentException('请先登录后读取云端偏好。', code: 'auth_required');
    }
    return rpc.read();
  }

  void showLatest(AgentPreferenceSnapshot snapshot) {
    state = AsyncData(snapshot);
  }
}

final agentBehaviorSummaryProvider =
    StreamProvider.autoDispose<AgentBehaviorSummary>(
      (ref) => ref.watch(agentRepositoryProvider).watchBehaviorSummary(),
    );

final agentGatewayProvider = Provider<AgentGateway>((ref) {
  const localUrl = String.fromEnvironment('CHECKD_AGENT_DEV_URL');
  const localToken = String.fromEnvironment('CHECKD_AGENT_DEV_TOKEN');
  if (localUrl.isNotEmpty) {
    return LocalAgentGateway(endpoint: Uri.parse(localUrl), token: localToken);
  }
  return SupabaseAgentGateway(ref.watch(supabaseClientProvider));
});

final agentUsesLocalGatewayProvider = Provider<bool>(
  (ref) => const String.fromEnvironment('CHECKD_AGENT_DEV_URL').isNotEmpty,
);

class AgentInteractionState {
  const AgentInteractionState({
    this.busy = false,
    this.error,
    this.pending,
    this.attachments = const [],
    this.connection,
    this.entityNames = const {},
    this.appliedSummary,
  });
  final bool busy;
  final String? error, connection;
  final AgentProposal? pending;
  final List<AgentAttachment> attachments;
  final Map<String, String> entityNames;
  final String? appliedSummary;
  AgentInteractionState copyWith({
    bool? busy,
    String? error,
    bool clearError = false,
    AgentProposal? pending,
    bool clearPending = false,
    List<AgentAttachment>? attachments,
    String? connection,
    Map<String, String>? entityNames,
    String? appliedSummary,
    bool clearAppliedSummary = false,
  }) => AgentInteractionState(
    busy: busy ?? this.busy,
    error: clearError ? null : error ?? this.error,
    pending: clearPending ? null : pending ?? this.pending,
    attachments: attachments ?? this.attachments,
    connection: connection ?? this.connection,
    entityNames: entityNames ?? this.entityNames,
    appliedSummary: clearAppliedSummary
        ? null
        : appliedSummary ?? this.appliedSummary,
  );
}

final agentInteractionProvider =
    NotifierProvider<AgentInteractionController, AgentInteractionState>(
      AgentInteractionController.new,
    );

class AgentInteractionController extends Notifier<AgentInteractionState> {
  var _generation = 0;
  final List<String> _schoolImportUserTurns = [];
  @override
  AgentInteractionState build() {
    ref.watch(agentOwnerProvider);
    _generation++;
    _schoolImportUserTurns.clear();
    return const AgentInteractionState();
  }

  bool _current(int generation, String owner) =>
      ref.mounted &&
      generation == _generation &&
      ref.read(agentOwnerGuardProvider)(owner);

  void addAttachments(List<AgentAttachment> added) {
    if (state.busy) return;
    final next = [...state.attachments, ...added];
    if (next.length > 6 ||
        next.fold<int>(0, (n, item) => n + item.images.length) > 12) {
      state = state.copyWith(error: '每次最多 6 个附件、合计 12 张图片或 PDF 页面。');
      return;
    }
    if (added.any((item) => item.kind == '教务课表')) {
      _schoolImportUserTurns.clear();
    }
    state = state.copyWith(attachments: next, clearError: true);
  }

  void removeAttachment(int index) {
    if (state.busy) return;
    final next = [...state.attachments]..removeAt(index);
    if (state.attachments[index].kind == '教务课表') {
      _schoolImportUserTurns.clear();
    }
    state = state.copyWith(attachments: next);
  }

  void dismissProposal() =>
      state = state.copyWith(clearPending: true, clearError: true);

  Future<bool> send(String input, {void Function()? onMessageSaved}) async {
    final request = input.trim();
    if (state.busy || request.isEmpty) return false;
    final generation = _generation;
    final owner = ref.read(agentOwnerProvider);
    final repository = ref.read(agentRepositoryProvider);
    final gateway = ref.read(agentGatewayProvider);
    final schoolTimetables = state.attachments
        .where((item) => item.kind == '教务课表')
        .toList();
    final hasStructuredTimetable = schoolTimetables.any(
      (item) => item.text.contains('星期\t节次\t周次\t课程名称\t教室\t教师'),
    );
    final attachments = schoolTimetables.isEmpty
        ? [...state.attachments]
        : schoolTimetables;
    state = state.copyWith(
      busy: true,
      clearError: true,
      clearPending: true,
      clearAppliedSummary: true,
    );
    try {
      final workspace = await repository.loadWorkspace();
      final context = await repository.buildContext();
      if (!_current(generation, owner)) return false;
      // The current message is supplied separately to the gateway, not twice in history.
      await repository.appendMessage(
        AgentChatMessage(
          role: 'user',
          text: request,
          createdAt: DateTime.now(),
        ),
      );
      if (!_current(generation, owner)) return false;
      onMessageSaved?.call();
      if (schoolTimetables.isNotEmpty) _schoolImportUserTurns.add(request);
      final localTerm = schoolTimetables.length == 1 && hasStructuredTimetable
          ? explicitSchoolTermFromTurns(_schoolImportUserTurns)
          : null;
      // A confirmed, structured timetable is deterministic data. Build a
      // complete proposal locally rather than requesting a potentially
      // truncated model response. It still goes through prepare and review.
      final modelProposal = localTerm == null
          ? await gateway.propose(
              request: request,
              context: context,
              history: workspace.messages,
              attachments: attachments,
            )
          : AgentProposal(
              id: const Uuid().v4(),
              reply: '已根据你确认的第一周日期和总周数生成本地课表预览，请核对后再确认写入。',
              contextRevision: context.revision,
              operations: buildSchoolTimetableOperations(
                attachment: schoolTimetables.single,
                firstWeekMonday: localTerm.firstWeekMonday,
                totalWeeks: localTerm.totalWeeks,
              ),
            );
      if (!_current(generation, owner)) return false;
      final proposal = localTerm == null
          ? _reviewModelProposal(modelProposal, request, attachments, context)
          : modelProposal;
      final prepared = proposal.hasChanges
          ? await repository.prepareProposal(proposal)
          : proposal;
      if (!_current(generation, owner)) return false;
      AgentApplyResult? automaticResult;
      final automatic =
          prepared.readyForConfirmation &&
          workspace.profile['autoApply'] == true &&
          !prepared.operations.any(
            (operation) => operation.action.contains('course'),
          );
      await repository.appendMessage(
        AgentChatMessage(
          role: 'assistant',
          text: [
            prepared.reply,
            ...prepared.questions,
            if (!prepared.hasChanges || automatic)
              ...prepared.warnings.map((warning) => '提醒：$warning'),
          ].where((part) => part.isNotEmpty).join('\n'),
          createdAt: DateTime.now(),
        ),
      );
      if (!_current(generation, owner)) return false;
      if (automatic) {
        // Retain an inspectable proposal when a stale/conflict write is refused.
        state = state.copyWith(
          pending: prepared,
          entityNames: _names(context.data),
        );
        automaticResult = await repository.applyProposal(prepared);
        if (!_current(generation, owner)) return false;
      }
      state = state.copyWith(
        busy: false,
        pending: prepared.hasChanges && automaticResult == null
            ? prepared
            : null,
        clearPending: !prepared.hasChanges || automaticResult != null,
        entityNames: _names(context.data),
        appliedSummary: automaticResult?.summary,
        attachments: automaticResult == null ? null : const [],
      );
      return true;
    } on Object catch (error) {
      if (_current(generation, owner)) {
        final message = _readable(error);
        final offerLocalPreview =
            hasStructuredTimetable &&
            error is AgentException &&
            error.code == 'truncated_proposal';
        state = state.copyWith(
          busy: false,
          error: offerLocalPreview ? '$message\n也可以选择「本地生成课表预览」核对课程。' : message,
        );
      }
      return false;
    }
  }

  AgentProposal _reviewModelProposal(
    AgentProposal proposal,
    String request,
    List<AgentAttachment> attachments,
    AgentContext context,
  ) {
    final schoolAttachments = attachments.where((item) => item.kind == '教务课表');
    final isSchoolImport = schoolAttachments.isNotEmpty;
    final inferStudyTime =
        !isSchoolImport &&
        !_pinnedTiming.hasMatch(request.replaceAll(_noFixedTime, '')) &&
        !proposal.operations.any(
          (op) =>
              op.action.contains('course') ||
              op.action == 'add_busy_period' ||
              _commitment.hasMatch(op.data['name']?.toString() ?? ''),
        );
    final delegated = _delegatedTiming.hasMatch(request);
    final availability = context.cloudData ?? context.data;
    final operations = <AgentOperation>[];
    var needsTermDates = false;
    var containsOtherChanges = false;
    for (final operation in proposal.operations) {
      final data = Map<String, Object?>.of(operation.data)
        ..remove('verifiedSchoolSemester')
        ..remove('schoolCourseImport');
      if (inferStudyTime &&
          operation.action == 'create_task' &&
          (data['kind'] ?? 'oneTime') == 'oneTime' &&
          data['date'] is String &&
          !data.containsKey('flexibleTime') &&
          data['scheduledAt'] == null &&
          data['durationMinutes'] is int &&
          _studyTitle.hasMatch(data['name']?.toString() ?? '')) {
        if (delegated) {
          data['flexibleTime'] = true;
        } else if (_copiesFreeWindow(data, availability['dailyAvailability'])) {
          // The model copied a whole free window as the end of a shorter
          // study block. Preserve its chosen start without granting reflow.
          data['endMinute'] =
              (data['startMinute'] as int) + (data['durationMinutes'] as int);
        }
      }
      if (isSchoolImport) {
        if (operation.action != 'create_course') {
          containsOtherChanges = true;
        } else if (data['semesterId'] is! String ||
            (data['semesterId'] as String).trim().isEmpty) {
          final named = data['semester'];
          if (named is String &&
              named.trim().isNotEmpty &&
              schoolTermDatesConfirmed(
                startValue: data['semesterStartsOn'],
                endValue: data['semesterEndsOn'],
                request: request,
                schoolAttachments: schoolAttachments.map((item) => item.text),
                userTurns: _schoolImportUserTurns,
              )) {
            data['verifiedSchoolSemester'] = true;
          } else {
            needsTermDates = true;
          }
        }
      }
      if (isSchoolImport && operation.action == 'create_course') {
        data['schoolCourseImport'] = true;
      }
      operations.add(
        AgentOperation(
          action: operation.action,
          entityId: operation.entityId,
          data: data,
        ),
      );
    }
    final needsReview = needsTermDates || containsOtherChanges;
    return AgentProposal(
      id: proposal.id,
      contextRevision: proposal.contextRevision,
      reply: needsReview ? '课表草稿还需要核对。' : proposal.reply,
      operations: needsReview ? const [] : operations,
      questions: [
        ...proposal.questions,
        if (needsTermDates) '请补充学年、学期名称、第一周起始日期和学期结束日期，或告诉我应使用哪个已设置的学期。',
        if (containsOtherChanges) '重新提取时请只新增本次课表里的课程。现有课程可以在课程管理中另行调整。',
      ],
      warnings: proposal.warnings,
    );
  }

  Future<void> preview(List<AgentOperation> operations, String reply) async {
    if (state.busy) return;
    final generation = _generation;
    final owner = ref.read(agentOwnerProvider);
    final repository = ref.read(agentRepositoryProvider);
    state = state.copyWith(busy: true, clearError: true);
    try {
      final context = await repository.buildContext();
      final proposal = await repository.prepareProposal(
        AgentProposal(
          id: const Uuid().v4(),
          reply: reply,
          contextRevision: context.revision,
          operations: operations,
        ),
      );
      if (_current(generation, owner)) {
        state = state.copyWith(
          busy: false,
          pending: proposal,
          entityNames: _names(context.data),
        );
      }
    } on Object catch (error) {
      if (_current(generation, owner)) {
        state = state.copyWith(busy: false, error: _readable(error));
      }
    }
  }

  Future<AgentApplyResult?> apply() async {
    final proposal = state.pending;
    if (state.busy || proposal == null || !proposal.readyForConfirmation) {
      return null;
    }
    final generation = _generation;
    final owner = ref.read(agentOwnerProvider);
    final repository = ref.read(agentRepositoryProvider);
    state = state.copyWith(busy: true, clearError: true);
    try {
      final result = await repository.applyProposal(proposal);
      if (!_current(generation, owner)) return null;
      state = state.copyWith(
        busy: false,
        clearPending: true,
        attachments:
            proposal.operations.any(
              (operation) => operation.data['schoolCourseImport'] == true,
            )
            ? state.attachments.where((item) => item.kind != '教务课表').toList()
            : const [],
        appliedSummary: result.summary,
      );
      if (proposal.operations.any(
        (operation) => operation.data['schoolCourseImport'] == true,
      )) {
        _schoolImportUserTurns.clear();
      }
      return result;
    } on Object catch (error) {
      if (_current(generation, owner)) {
        state = state.copyWith(busy: false, error: _readable(error));
      }
      return null;
    }
  }

  Future<AgentApplyResult?> undo() async {
    if (state.busy) return null;
    final generation = _generation;
    final owner = ref.read(agentOwnerProvider);
    final repository = ref.read(agentRepositoryProvider);
    state = state.copyWith(busy: true, clearError: true);
    try {
      final result = await repository.undoLast();
      if (!_current(generation, owner)) return null;
      state = state.copyWith(
        busy: false,
        clearPending: true,
        clearAppliedSummary: true,
      );
      return result;
    } on Object catch (error) {
      if (_current(generation, owner)) {
        state = state.copyWith(busy: false, error: _readable(error));
      }
      return null;
    }
  }

  Future<void> diagnose() async {
    if (state.busy) return;
    final generation = _generation;
    final owner = ref.read(agentOwnerProvider);
    state = state.copyWith(busy: true, clearError: true);
    try {
      final result = await ref.read(agentGatewayProvider).diagnose();
      if (_current(generation, owner)) {
        state = state.copyWith(busy: false, connection: result);
      }
    } on Object catch (error) {
      if (_current(generation, owner)) {
        state = state.copyWith(busy: false, error: _readable(error));
      }
    }
  }

  String _readable(Object error) => error is AgentException
      ? error.message
      : error is FormatException
      ? error.message
      : '这次操作没有完成，请重试。';

  Map<String, String> _names(Object? value) {
    final result = <String, String>{};
    void visit(Object? item) {
      if (item is Map) {
        final id = item['id'];
        final title = item['name'] ?? item['title'];
        if (id is String && title is String) result[id] = title;
        item.values.forEach(visit);
      } else if (item is List) {
        item.forEach(visit);
      }
    }

    visit(value);
    return result;
  }
}
