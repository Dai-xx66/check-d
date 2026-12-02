import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../domain/agent_models.dart';

abstract interface class AgentGateway {
  Future<AgentProposal> propose({
    required String request,
    required AgentContext context,
    required List<AgentChatMessage> history,
    List<AgentAttachment> attachments = const [],
  });
  Future<String> diagnose();
}

// Stored replies may be longer than a history turn accepted by the gateway.
String _historyText(String text) {
  const limit = 12000;
  const suffix = '\n[较长的历史消息已省略后文]';
  if (text.length <= limit) return text;
  var end = limit - suffix.length;
  final lastUnit = text.codeUnitAt(end - 1);
  if (lastUnit >= 0xd800 && lastUnit <= 0xdbff) end--;
  return '${text.substring(0, end)}$suffix';
}

Map<String, Object?> _requestBody(
  String request,
  AgentContext context,
  List<AgentChatMessage> history,
  List<AgentAttachment> attachments,
) {
  if (request.trim().isEmpty) throw const AgentException('请先写下想让智能体帮忙的事。');
  if (request.length > 12000) {
    throw const AgentException('单次要求最多12000字，请拆成几次发送。');
  }
  if (attachments.length > 6 ||
      attachments.fold(0, (int n, a) => n + a.images.length) > 12) {
    throw const AgentException('每次最多6个附件、12张图片或扫描页。');
  }
  if (attachments.fold(0, (int n, a) => n + a.text.length) > 60000) {
    throw const AgentException('附件正文超过60000字，请拆分发送；附件会保留。');
  }
  if (attachments.fold<int>(0, (n, a) => n + a.encodedSize) >
      17 * 1024 * 1024) {
    throw const AgentException('这组附件处理后仍过大，请减少图片或扫描页，分批发送；附件会保留。');
  }
  final recent = history.length > 12
      ? history.sublist(history.length - 12)
      : history;
  return {
    'request': request.trim(),
    'context': context.toJson(),
    'history': recent
        .map(
          (m) => {
            'role': m.role == 'user' ? 'user' : 'assistant',
            'text': _historyText(m.text),
          },
        )
        .toList(),
    'attachments': attachments.map((a) => a.toJson()).toList(),
  };
}

const _networkError = AgentException('无法连接云端，请检查网络后重试。', code: 'network_error');
const _requestTimeout = AgentException(
  '等待智能体网关响应超时，请稍后重试。',
  code: 'request_timeout',
);
const _invalidGatewayReply = AgentException(
  '智能体网关返回的格式异常，请稍后重试。',
  code: 'invalid_gateway_reply',
);

AgentException _safeError(Object? data, int status) {
  // The SDK reports transport failures with status zero and no HTTP response.
  if (status == 0) {
    return data is TimeoutException ? _requestTimeout : _networkError;
  }
  final code = switch (data) {
    {'error': {'code': final String code}} ||
    {'code': final String code} => code,
    _ => null,
  };
  final message = switch (code) {
    'auth_required' => '请先登录CheckD后使用云端智能体。',
    'auth_service_unavailable' => '云端暂时无法验证登录状态，请稍后重试。',
    'quota_service_unavailable' => '云端暂时无法核对智能体额度，请稍后重试。',
    'model_not_configured' => '管理员尚未配置模型密钥。',
    'invalid_server_config' => '云端模型配置有误，请联系管理员。',
    'gateway_error' => '智能体网关处理请求时出错（HTTP $status），请稍后重试。',
    'method_not_allowed' => '智能体网关不支持本次请求方式，请联系管理员。',
    'invalid_request' => '云端无法读取本次请求，请检查输入后重新发送。',
    'invalid_context' => '本次日程资料不完整或过长，云端无法读取。请联系管理员核对。',
    'invalid_history' => '云端无法读取本次对话记录，请联系管理员核对。',
    'request_too_large' || 'attachment_limit' => '本次请求超过大小或数量限制，请减少附件或分批发送。',
    'invalid_attachment' => '附件格式或说明不符合要求，请检查后重新添加。',
    'invalid_image' => '图片格式或大小不符合要求，请缩小图片或换用 PNG、JPEG、WEBP。',
    'quota_exceeded' => '请求较频繁或今日额度已用完，请稍后再试。',
    'model_busy' => '模型服务繁忙，请稍后重试。',
    'model_unavailable' => '暂时无法连接模型服务，请稍后重试。',
    'model_timeout' => '模型响应超时，请稍后重试。',
    'model_content_filtered' => '模型未能返回这项内容，请调整表述后重试。',
    'origin_not_allowed' => '当前网页来源尚未被云端允许，请联系管理员。',
    'vision_unavailable' => '当前模型不支持图片，请先提取正文。',
    'truncated_proposal' => '模型回复过长，未能生成完整方案。本次没有写入任何安排。可以要求只列要点，或分批重试。',
    'model_reply_too_large' => '模型回复过大，未生成方案，本次没有写入课程或计划。请缩小范围后重试。',
    'invalid_proposal' ||
    'invalid_model_reply' ||
    'empty_model_reply' => '模型回复格式不完整或无法识别，未生成方案，本次没有写入课程或计划。请重试。',
    'protected_field' => '模型提案包含不允许修改的字段，已拒绝，本次没有写入课程或计划。请调整要求后重试。',
    'unsupported_operation' => '模型提案包含暂不支持的操作，已拒绝，本次没有写入课程或计划。请调整要求后重试。',
    _ => null,
  };
  if (message != null && code != null) {
    return AgentException(message, code: code);
  }
  // Only expose the HTTP status for unrecognized platform or proxy errors.
  final guidance = switch (status) {
    401 => '登录状态已失效，请重新登录',
    403 => '智能体网关拒绝了本次请求，请联系管理员',
    404 => '找不到云端智能体入口，请联系管理员核对部署',
    408 || 504 => '等待智能体网关响应超时，请稍后重试',
    413 => '本次请求过大，请减少附件或分批发送',
    429 => '请求受到频率限制，请稍后重试',
    502 || 503 => '智能体网关暂时无法处理请求，请稍后重试',
    _ => '智能体请求失败，请联系管理员核对',
  };
  return AgentException('$guidance（HTTP $status）。', code: 'http_$status');
}

class SupabaseAgentGateway implements AgentGateway {
  SupabaseAgentGateway(this.client);
  final SupabaseClient? client;

  Future<Map<String, dynamic>> _invoke(Map<String, Object?> body) async {
    final current = client;
    if (current == null) {
      throw const AgentException(
        '尚未配置云端连接，请联系管理员。',
        code: 'cloud_unconfigured',
      );
    }
    if (current.auth.currentSession == null) {
      throw const AgentException('请先登录后使用云端智能体。', code: 'auth_required');
    }
    final owner = current.auth.currentUser?.id;
    try {
      final response = await current.functions
          .invoke('checkd-agent', body: body)
          .timeout(const Duration(seconds: 100));
      if (current.auth.currentUser?.id != owner) {
        throw const AgentException('账号已切换，已丢弃旧账号的回复。', code: 'account_changed');
      }
      if (response.status < 200 || response.status >= 300) {
        throw _safeError(response.data, response.status);
      }
      final data = response.data;
      if (data is! Map<String, dynamic>) throw _invalidGatewayReply;
      return data;
    } on FunctionException catch (error) {
      throw _safeError(error.details, error.status);
    } on TimeoutException {
      throw _requestTimeout;
    } on FormatException {
      throw _invalidGatewayReply;
    } on AgentException {
      rethrow;
    } catch (_) {
      throw _networkError;
    }
  }

  @override
  Future<AgentProposal> propose({
    required String request,
    required AgentContext context,
    required List<AgentChatMessage> history,
    List<AgentAttachment> attachments = const [],
  }) async => AgentProposal.fromJson(
    await _invoke(_requestBody(request, context, history, attachments)),
  );
  @override
  Future<String> diagnose() async {
    final reply = (await _invoke({'mode': 'diagnose'}))['reply'];
    if (reply is! String || reply.trim().isEmpty) throw _invalidGatewayReply;
    return reply;
  }
}

/// Development bridge only. The temporary local token is not a model API key.
class LocalAgentGateway implements AgentGateway {
  LocalAgentGateway({
    required this.endpoint,
    required this.token,
    http.Client? client,
  }) : _client = client ?? http.Client() {
    if (!{'127.0.0.1', 'localhost', '::1'}.contains(endpoint.host) ||
        !{'http', 'https'}.contains(endpoint.scheme) ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        token.length < 16) {
      throw ArgumentError('本机联调仅允许带临时令牌的localhost接口。');
    }
  }
  final Uri endpoint;
  final String token;
  final http.Client _client;
  Future<Map<String, dynamic>> _send(Map<String, Object?> body) async {
    try {
      final response = await _client
          .post(
            endpoint,
            headers: {
              'content-type': 'application/json',
              'x-checkd-dev-token': token,
            },
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 100));
      Object? decoded;
      try {
        decoded = jsonDecode(response.body);
      } catch (_) {
        throw const AgentException('本机服务返回格式错误，请重试。');
      }
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw _safeError(decoded, response.statusCode);
      }
      return Map<String, dynamic>.from(decoded as Map);
    } on TimeoutException {
      throw const AgentException('模型响应超时，请重试。', code: 'model_timeout');
    } on AgentException {
      rethrow;
    } catch (_) {
      throw const AgentException('本机联调服务未启动或网络不可用。', code: 'network_error');
    }
  }

  @override
  Future<AgentProposal> propose({
    required String request,
    required AgentContext context,
    required List<AgentChatMessage> history,
    List<AgentAttachment> attachments = const [],
  }) async => AgentProposal.fromJson(
    await _send(_requestBody(request, context, history, attachments)),
  );
  @override
  Future<String> diagnose() async =>
      (await _send({'mode': 'diagnose'}))['reply'] as String? ?? '本机模型连接可用。';
}

/// Explicit offline preview; never selected as a silent cloud-error fallback.
class DemoAgentGateway implements AgentGateway {
  const DemoAgentGateway();
  @override
  Future<String> diagnose() async => '本地演练模式：未调用云端模型。';
  @override
  Future<AgentProposal> propose({
    required String request,
    required AgentContext context,
    required List<AgentChatMessage> history,
    List<AgentAttachment> attachments = const [],
  }) async => AgentProposal(
    id: const Uuid().v4(),
    reply: '这是本地演练，未调用模型。你可以先填写目标与可用时间，再连接云端生成真实方案。',
    contextRevision: context.revision,
    warnings: const ['演练不会假装生成真实模型计划。'],
  );
}
