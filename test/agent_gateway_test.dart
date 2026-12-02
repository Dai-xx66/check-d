import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:check_d/features/agent/data/agent_gateway.dart';
import 'package:check_d/features/agent/domain/agent_models.dart';

void main() {
  final context = AgentContext(
    ownerId: 'private-owner',
    revision: 'r1',
    data: const {'tasks': []},
  );
  const token = 'temporary-local-token';
  LocalAgentGateway gateway(MockClient client) => LocalAgentGateway(
    endpoint: Uri.parse('http://127.0.0.1:8766/agent'),
    token: token,
    client: client,
  );

  group('authenticated Supabase function errors', () {
    late SupabaseAgentGateway cloud;
    late Future<http.Response> Function(http.Request) respond;
    setUp(() async {
      final transport = MockClient((request) {
        expect(request.url.path, '/functions/v1/checkd-agent');
        return respond(request);
      });
      final client = SupabaseClient(
        'https://checkd.example.test',
        'test-only-publishable-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: transport,
      );
      addTearDown(() async {
        await client.dispose();
        transport.close();
      });
      await client.auth.setInitialSession(
        jsonEncode({
          'user': {'id': 'test-owner'},
          'token_type': 'bearer',
          'access_token': 'test-only-access-token',
        }),
      );
      cloud = SupabaseAgentGateway(client);
    });

    Matcher failure(String code, String guidance) => throwsA(
      isA<AgentException>()
          .having((e) => e.code, 'code', code)
          .having(
            (e) => e.message,
            'safe guidance',
            allOf(contains(guidance), isNot(contains('private-detail'))),
          ),
    );

    test('fetch failure and timeout retain distinct guidance', () async {
      respond = (_) async => throw http.ClientException('private-detail');
      await expectLater(cloud.diagnose(), failure('network_error', '检查网络'));
      respond = (_) async => throw TimeoutException('private-detail');
      await expectLater(cloud.diagnose(), failure('request_timeout', '网关响应超时'));
    });

    for (final (code, status, guidance) in [
      ('auth_service_unavailable', 503, '验证登录状态'),
      ('quota_service_unavailable', 503, '核对智能体额度'),
      ('quota_exceeded', 429, '今日额度'),
      ('model_timeout', 504, '模型响应超时'),
      ('gateway_error', 503, '网关处理请求时出错'),
      ('invalid_context', 400, '日程资料'),
      ('invalid_history', 400, '对话记录'),
      ('invalid_attachment', 400, '附件格式'),
      ('invalid_image', 400, '图片格式'),
      ('request_too_large', 413, '分批发送'),
    ]) {
      test('reports $code without the response body', () async {
        respond = (_) async => http.Response(
          jsonEncode({
            'error': {'code': code, 'message': 'private-detail'},
          }),
          status,
          headers: {'content-type': 'application/json'},
        );
        await expectLater(
          cloud.propose(request: '你好', history: [], context: context),
          failure(code, guidance),
        );
      });
    }

    test(
      'relay and unrecognized proxy errors expose only safe status guidance',
      () async {
        respond = (_) async => http.Response(
          '{"code":"private-detail","message":"private-detail"}',
          404,
          headers: {
            'content-type': 'application/json',
            'x-relay-error': 'true',
          },
        );
        await expectLater(cloud.diagnose(), failure('http_404', 'HTTP 404'));
        respond = (_) async => http.Response('private-detail', 504);
        await expectLater(cloud.diagnose(), failure('http_504', '网关响应超时'));
        respond = (_) async => http.Response(
          '{"error":{"code":"private-detail","message":"private-detail"}}',
          418,
          headers: {'content-type': 'application/json'},
        );
        await expectLater(cloud.diagnose(), failure('http_418', 'HTTP 418'));
      },
    );

    test(
      'a malformed success response is reported as a gateway reply error',
      () async {
        for (final body in ['private-detail', '{}', '[]', '{"reply":" "}']) {
          respond = (_) async => http.Response(
            body,
            200,
            headers: {'content-type': 'application/json'},
          );
          await expectLater(
            cloud.diagnose(),
            failure('invalid_gateway_reply', '格式异常'),
          );
        }
        respond = (_) async => http.Response(
          '{"reply":"ok"}',
          200,
          headers: {'content-type': 'application/json'},
        );
        expect(await cloud.diagnose(), 'ok');
      },
    );
  });

  test(
    'loopback bridge sends only scoped context and last twelve messages',
    () async {
      final bridge = gateway(
        MockClient((request) async {
          expect(request.headers['x-checkd-dev-token'], token);
          final sent = jsonDecode(request.body) as Map;
          expect(sent['context']['revision'], 'r1');
          expect(sent['context'].containsKey('ownerId'), false);
          expect((sent['history'] as List).length, 12);
          expect(sent['history'][0]['text'], 'message 2');
          expect(request.body.contains('apiKey'), false);
          return http.Response(
            jsonEncode({
              'id': 'p1',
              'reply': '只有查询，没有改动。',
              'contextRevision': 'r1',
              'operations': [],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      final proposal = await bridge.propose(
        request: '查询',
        context: context,
        history: [
          for (var i = 0; i < 14; i++)
            AgentChatMessage(
              role: 'user',
              text: 'message $i',
              createdAt: DateTime(2026, 11, 23),
            ),
        ],
      );
      expect(proposal.hasChanges, false);
    },
  );
  test(
    'an oversized stored reply still allows a follow-up planning request',
    () async {
      final original = '🐑' * 10000;
      final history = [
        AgentChatMessage(
          role: 'assistant',
          text: original,
          createdAt: DateTime(2026, 11, 30),
        ),
      ];
      final bridge = gateway(
        MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          final text = (body['history'] as List).single['text'] as String;
          expect(text.length, lessThanOrEqualTo(12000));
          expect(text, startsWith('🐑'));
          expect(text, contains('已省略'));
          expect(utf8.decode(utf8.encode(text)), text);
          return http.Response(
            jsonEncode({'id': 'p2', 'reply': 'ok', 'contextRevision': 'r1'}),
            200,
          );
        }),
      );
      await bridge.propose(
        request: '请按七天安排',
        context: context,
        history: history,
      );
      expect(history.single.text, original);
    },
  );
  test(
    'provider bodies and credentials never become user-facing errors',
    () async {
      final bridge = gateway(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'code': 'model_not_configured',
                'message': 'private-provider-body',
              },
            }),
            503,
          ),
        ),
      );
      await expectLater(
        bridge.propose(request: '查询', context: context, history: []),
        throwsA(
          isA<AgentException>().having(
            (e) => e.message,
            'safe message',
            '管理员尚未配置模型密钥。',
          ),
        ),
      );
    },
  );
  test(
    'truncated proposals explain retry without exposing provider text',
    () async {
      final bridge = gateway(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {
                'code': 'truncated_proposal',
                'message': 'private-provider-body',
              },
            }),
            502,
          ),
        ),
      );
      await expectLater(
        bridge.propose(request: '未来七天共安排七小时学习', context: context, history: []),
        throwsA(
          isA<AgentException>()
              .having((e) => e.code, 'code', 'truncated_proposal')
              .having(
                (e) => e.message,
                'safe actionable error',
                allOf(
                  contains('完整方案'),
                  contains('本次没有写入'),
                  contains('分批'),
                  isNot(contains('课表')),
                  isNot(contains('private-provider-body')),
                ),
              ),
        ),
      );
    },
  );
  for (final (code, guidance) in [
    ('model_content_filtered', '调整表述'),
    ('model_unavailable', '连接模型服务'),
    ('invalid_model_reply', '无法识别'),
  ]) {
    test('$code is distinct from a truncated planning reply', () async {
      final bridge = gateway(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'error': {'code': code, 'message': 'private-provider-body'},
            }),
            502,
          ),
        ),
      );
      await expectLater(
        bridge.propose(request: '安排七小时', context: context, history: []),
        throwsA(
          isA<AgentException>()
              .having((e) => e.code, 'code', code)
              .having(
                (e) => e.message,
                'safe guidance',
                allOf(
                  contains(guidance),
                  isNot(contains('课表')),
                  isNot(contains('private-provider-body')),
                ),
              ),
        ),
      );
    });
  }
  test(
    'oversized attachment text fails before sending and leaves caller data intact',
    () async {
      var sent = false;
      final bridge = gateway(
        MockClient((_) async {
          sent = true;
          return http.Response('{}', 200);
        }),
      );
      final attachments = [
        AgentAttachment(name: 'notes.txt', kind: 'text', text: '字' * 60001),
      ];
      await expectLater(
        bridge.propose(
          request: '分析',
          context: context,
          history: [],
          attachments: attachments,
        ),
        throwsA(isA<AgentException>()),
      );
      expect(sent, false);
      expect(attachments.single.text.length, 60001);
    },
  );
  test(
    'invalid model actions are rejected instead of treated as executable proposals',
    () async {
      final bridge = gateway(
        MockClient(
          (_) async => http.Response(
            jsonEncode({
              'id': 'p',
              'reply': '操作',
              'contextRevision': 'r1',
              'operations': [
                {
                  'action': 'execute',
                  'data': {'sql': 'anything'},
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
      );
      await expectLater(
        bridge.propose(request: '查询', context: context, history: []),
        throwsFormatException,
      );
    },
  );
  test(
    'local configuration cannot accidentally send context to a public server',
    () {
      expect(
        () => LocalAgentGateway(
          endpoint: Uri.parse('https://example.com/agent'),
          token: token,
        ),
        throwsArgumentError,
      );
      expect(
        () => LocalAgentGateway(
          endpoint: Uri.parse('http://localhost/agent?token=private'),
          token: token,
        ),
        throwsArgumentError,
      );
      expect(
        () => LocalAgentGateway(
          endpoint: Uri.parse('http://localhost/agent'),
          token: 'short',
        ),
        throwsArgumentError,
      );
    },
  );
  test(
    'unconfigured production fails clearly instead of silently simulating success',
    () async {
      await expectLater(
        SupabaseAgentGateway(null).diagnose(),
        throwsA(
          isA<AgentException>().having(
            (e) => e.code,
            'code',
            'cloud_unconfigured',
          ),
        ),
      );
    },
  );
}
