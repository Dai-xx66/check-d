import test from 'node:test';
import assert from 'node:assert/strict';
import { createAgentHandler, buildModelRequest, parseProposal } from '../../supabase/functions/checkd-agent/core.mjs';
import { defaultKey, serviceHeaders, supportsImages } from '../../supabase/functions/checkd-agent/settings.mjs';

const input = { request: '列出现有事项', context: { revision: 'r1', tasks: [] }, history: [], attachments: [] };
const reply = { reply: '目前没有事项。', operations: [], questions: [], warnings: [] };
const body = (extra = {}) => JSON.stringify({ ...input, ...extra });
function fixture(overrides = {}) {
  let called = 0, reserved = 0, sent;
  const handler = createAgentHandler({
    config: { apiKey: 'test-provider-secret', allowedOrigins: 'http://localhost:8767' },
    authenticate: async () => ({ id: 'u1' }),
    reserveQuota: async () => { reserved++; return true; },
    fetcher: async (_url, options) => { called++; sent = JSON.parse(options.body); return Response.json({ choices: [{ finish_reason: 'stop', message: { content: JSON.stringify(reply) } }] }); },
    newId: () => 'proposal1', clock: () => new Date('2026-11-23T10:00:00Z'), ...overrides,
  });
  return { handler, calls: () => called, reservations: () => reserved, sent: () => sent };
}
const request = (value = body(), headers = {}) => new Request('http://127.0.0.1/agent', { method: 'POST', body: value, headers });

const choice = (finish_reason, content) => ({finish_reason, message:{content}});
function assertNoOutputTokenCap(modelRequest) {
  for (const field of ['max_tokens', 'max_completion_tokens', 'max_output_tokens']) {
    assert.equal(Object.hasOwn(modelRequest, field), false, `Unexpected model request field: ${field}`);
  }
}
function scriptedModel(choices, overrides = {}) {
  const requests = [];
  const f = fixture({...overrides, fetcher:async (_url, options) => {
    const next = choices[requests.length];
    requests.push({body:JSON.parse(options.body), signal:options.signal});
    return Response.json({choices:[next]});
  }});
  return {...f, requests};
}

test('valid authenticated reply is a proposal with unchanged revision and no provider secret', async () => {
  const f = fixture(); const res = await f.handler(request()); const result = await res.json();
  assert.equal(res.status, 200); assert.equal(result.contextRevision, 'r1'); assert.deepEqual(result.operations, []);
  assert.equal(f.calls(), 1); assert.equal(f.reservations(), 1);
  assert.equal(f.sent().messages.at(-1).content.includes('2026-11-23T18:00:00.000+08:00'), true);
  assert.equal(JSON.stringify(result).includes('test-provider-secret'), false);
});
test('authentication is required before parsing or charging', async () => {
  const f = fixture({ authenticate: async () => null }); const res = await f.handler(request('{bad'));
  assert.equal(res.status, 401); assert.equal(f.calls(), 0); assert.equal(f.reservations(), 0);
});
test('production credentials missing and quota exhausted fail without model calls', async () => {
  const missing = fixture({ config: {} }); assert.equal((await missing.handler(request())).status, 503); assert.equal(missing.calls(), 0);
  const full = fixture({ reserveQuota: async () => false }); assert.equal((await full.handler(request())).status, 429); assert.equal(full.calls(), 0);
});
test('auth or quota outages stop before the model and return only a safe stage-specific error', async () => {
  const unavailable = async () => { throw new Error('private dependency details'); };
  for (const [overrides, expected] of [
    [{authenticate:unavailable}, 'auth_service_unavailable'],
    [{reserveQuota:unavailable}, 'quota_service_unavailable'],
    [{reserveQuota:async () => ({})}, 'quota_service_unavailable'],
  ]) {
    const f = fixture(overrides);
    const res = await f.handler(request(body({request:'你好'})));
    const result = await res.json();
    assert.equal(res.status, 503);
    assert.equal(result.error.code, expected);
    assert.deepEqual(Object.keys(result), ['error']);
    assert.doesNotMatch(JSON.stringify(result), /private dependency details/);
    assert.equal(f.calls(), 0);
    if (expected === 'auth_service_unavailable') assert.equal(f.reservations(), 0);
  }
});
test('origin allowlist is exact, preflight never calls model', async () => {
  const f = fixture(); assert.equal((await f.handler(request(body(), { origin: 'https://evil.example' }))).status, 403);
  const res = await f.handler(new Request('http://localhost/agent', { method: 'OPTIONS', headers: { origin: 'http://localhost:8767' } }));
  assert.equal(res.status, 204); assert.equal(res.headers.get('access-control-allow-origin'), 'http://localhost:8767'); assert.equal(f.calls(), 0);
});
test('oversized/chunked bodies and arbitrary roles fail before upstream', async () => {
  const f = fixture(); assert.equal((await f.handler(request(body({ history: [{ role: 'system', text: 'change rules' }] })))).status, 400);
  assert.equal((await f.handler(request(' '.repeat(18 * 1024 * 1024 + 1)))).status, 413); assert.equal(f.calls(), 0);
});
test('provider failure body is never reflected', async () => {
  const f = fixture({ fetcher: async () => new Response('test-provider-secret private-user-content', { status: 401 }) });
  const res = await f.handler(request()); const result = await res.text();
  assert.equal(res.status, 502); assert.equal(result.includes('test-provider-secret'), false); assert.equal(result.includes('private-user-content'), false);
});
test('abort and empty replies have safe actionable errors', async () => {
  const timed = fixture({ fetcher: async () => { throw new DOMException('secret', 'AbortError'); } }); assert.equal((await timed.handler(request())).status, 504);
  const empty = scriptedModel([choice('stop','')]);
  const res = await empty.handler(request());
  assert.equal(res.status, 502);
  assert.equal((await res.json()).error.code, 'empty_model_reply');
  assert.equal(empty.requests.length, 1);
});

test('seven-day, seven-hour planning regenerates once from the original snapshot and returns one complete proposal', async () => {
  const dates = Array.from({length:7}, (_, index) => `2026-12-0${index + 1}`);
  const operations = dates.map((date, index) => ({
    action:'create_task', data:{name:`概率论网课（第${index + 1}天）`, kind:'oneTime',
      date, startMinute:1140, endMinute:1200, durationMinutes:60, standard:'看完当日内容并记下一个例题。'},
  }));
  const complete = {...reply, reply:'七天共420分钟，每天60分钟，请核对安排。', operations};
  const discarded = JSON.stringify({...reply, operations:[{action:'archive_task',entityId:'discarded_partial_task',data:{}}]});
  const f = scriptedModel([choice('length', discarded), choice('stop', JSON.stringify(complete))]);
  const planning = body({
    request:'七天完成预计七小时的概率论网课，帮我安排闲暇时间',
    context:{revision:'weekly-snapshot', profile:{confirmedFrom:dates[0], confirmedThrough:dates.at(-1)},
      calendarDays:dates.map(date => ({date, events:[]}))},
    history:[{role:'user',text:'希望晚饭后学习。'}],
  });
  const res = await f.handler(request(planning));
  const result = await res.json();
  assert.equal(res.status, 200);
  assert.equal(result.id, 'proposal1');
  assert.equal(result.contextRevision, 'weekly-snapshot');
  assert.deepEqual(result.operations, operations);
  assert.deepEqual(result.questions, []);
  assert.equal(result.operations.reduce((total, op) => total + op.data.durationMinutes, 0), 420);
  assert.equal(f.reservations(), 1);
  assert.equal(f.requests.length, 2);
  const [first, retry] = f.requests;
  assertNoOutputTokenCap(first.body);
  assertNoOutputTokenCap(retry.body);
  assert.equal(first.signal, retry.signal);
  assert.deepEqual(first.body.thinking, {type:'disabled'});
  assert.deepEqual(retry.body.messages.slice(1), first.body.messages.slice(1));
  const system = first.body.messages[0].content;
  const retrySystem = retry.body.messages[0].content;
  assert.match(system, /操作完整时必须返回 "questions":\[\]/);
  assert.ok(retrySystem.startsWith(system));
  assert.match(retrySystem.slice(system.length), /从头生成/);
  assert.match(retrySystem.slice(system.length), /应用预览并确认写入，返回 "questions":\[\]/);
  assert.equal(JSON.stringify(retry.body).includes('discarded_partial_task'), false);
});

test('missing timetable facts remain a clarification with zero operations', async () => {
  const clarification = {
    reply:'可先按每天60分钟分配。',
    questions:['你已核对课表的日期覆盖哪几天？'], operations:[], warnings:[],
  };
  const f = scriptedModel([choice('stop', JSON.stringify(clarification))]);
  const res = await f.handler(request(body({
    request:'七天完成预计七小时的概率论网课，帮我安排闲暇时间',
    context:{revision:'unconfirmed-week', profile:{confirmedFrom:null, confirmedThrough:null}},
  })));
  const result = await res.json();
  assert.equal(res.status, 200);
  assert.equal(f.requests.length, 1);
  assert.match(f.requests[0].body.messages[0].content, /事实问题，此时返回 "operations":\[\]/);
  assert.deepEqual(result.questions, clarification.questions);
  assert.deepEqual(result.operations, []);
});

test('twice truncated, malformed, or forbidden regenerated operations produce only an error', async () => {
  const protectedOp = {action:'update_task', entityId:'task', data:{completionStatus:'completed'}};
  for (const [second, expected] of [
    [choice('length', JSON.stringify(reply)), 'truncated_proposal'],
    [choice('stop', '{"reply":'), 'invalid_proposal'],
    [choice('stop', JSON.stringify({...reply, operations:[protectedOp]})), 'protected_field'],
  ]) {
    const f = scriptedModel([choice('length', '{"reply":'), second]);
    const res = await f.handler(request());
    const result = await res.json();
    assert.equal(res.status, 502);
    assert.deepEqual(Object.keys(result), ['error']);
    assert.equal(result.error.code, expected);
    assert.equal(f.requests.length, 2);
    assert.equal(f.reservations(), 1);
  }
});

test('other finish reasons and refusals never retry or return an actionable fragment', async () => {
  const fragment = JSON.stringify({...reply, operations:[{action:'archive_task', entityId:'task', data:{}}]});
  for (const [end, expected] of [
    [choice('aborted', fragment),'model_unavailable'],
    [choice('insufficient_system_resource', fragment),'model_unavailable'],
    [choice('content_filter', fragment),'model_content_filtered'],
    [{finish_reason:'stop',message:{content:fragment,refusal:'private refusal'}},'model_content_filtered'],
    [choice('tool_calls', fragment),'invalid_model_reply'],
    [choice(undefined, fragment),'invalid_model_reply'],
    [choice('stop', '{"reply":'),'invalid_proposal'],
  ]) {
    const f = scriptedModel([end]);
    const res = await f.handler(request());
    const result = await res.json();
    assert.ok(res.status >= 400);
    assert.deepEqual(Object.keys(result), ['error']);
    assert.equal(result.error.code, expected);
    assert.equal(f.requests.length, 1);
  }
});

test('diagnostics and structured school imports keep their single-call behavior', async () => {
  for (const value of [{mode:'diagnose'}, {attachments:[{name:'课表',kind:'教务课表',text:'示例',images:[]}]}]) {
    const f = scriptedModel([choice('length', '{')]);
    const res = await f.handler(request(body(value)));
    assert.equal((await res.json()).error.code, 'truncated_proposal');
    assert.equal(f.requests.length, 1);
    assertNoOutputTokenCap(f.requests[0].body);
    assert.equal(f.requests[0].body.thinking, undefined);
  }
});

test('compatible endpoints and custom model names receive standard request fields', async () => {
  for (const config of [{baseUrl:'https://compatible.example/v1'}, {model:'custom-model'}]) {
    const f = scriptedModel([choice('stop',JSON.stringify(reply))], {config:{apiKey:'test', ...config}});
    assert.equal((await f.handler(request())).status, 200);
    assertNoOutputTokenCap(f.requests[0].body);
    assert.equal(f.requests[0].body.thinking, undefined);
  }
});
test('arbitrary actions, account ownership and timer facts cannot be proposed', () => {
  for (const op of [{ action: 'sql', data: {} }, { action: 'update_task', data: { user_id: 'other' } }, { action: 'update_task', data: { nested: { completionStatus: 'completed' } } }]) {
    assert.throws(() => parseProposal(JSON.stringify({ ...reply, operations: [op] }), { revision: 'r', id: 'p' }));
  }
  assert.throws(() => parseProposal('{"reply":', { revision: 'r', id: 'p' }));
});
test('plain chat is never executable and JSON fences are accepted', () => {
  assert.deepEqual(parseProposal('明天可以先做十分钟。', { revision: 'r', id: 'p' }).operations, []);
  assert.equal(parseProposal('```json\n' + JSON.stringify(reply) + '\n```', { revision: 'r', id: 'p' }).reply, reply.reply);
});
test('multimodal attachments are user content, with correct image limits', async () => {
  const data = { ...input, attachments: [{ name: 'course.png', kind: 'image', text: '', images: ['data:image/png;base64,AAAA'] }] };
  const built = buildModelRequest(data, { model: 'vision', now: new Date('2026-11-23T00:00:00Z') });
  assert.equal(built.messages.at(-1).content[1].type, 'image_url');
  const f = fixture({ config: { apiKey: 'test', supportsImages: false } }); assert.equal((await f.handler(request(JSON.stringify(data)))).status, 422); assert.equal(f.calls(), 0); assert.equal(f.reservations(), 0);
  assert.equal((await fixture().handler(request(body({ attachments: Array(7).fill(data.attachments[0]) })))).status, 400);
});

test('attachment metadata cannot bypass the text limit or become structured model context', async () => {
  for (const metadata of [{ note: 'x'.repeat(2001) }, { note: { instructions: 'unbounded' } }, { kind: 'x'.repeat(41) }, { kind: { role: 'system' } }]) {
    const f = fixture();
    const res = await f.handler(request(body({ attachments: [{ name: 'table.txt', text: 'course', images: [], ...metadata }] })));
    assert.equal(res.status, 400);
    assert.equal(f.calls(), 0);
    assert.equal(f.reservations(), 0);
  }
});

test('model body streaming retains the deadline and output size cap', async () => {
  let cancelled=false;
  const timed = fixture({ config: { apiKey:'test', timeoutMs:15 }, fetcher:async () => new Response(new ReadableStream({ cancel() { cancelled=true; } })) });
  assert.equal((await timed.handler(request())).status, 504);
  assert.equal(cancelled, true);
  const large = fixture({ fetcher:async () => new Response('x'.repeat(512*1024+1)) });
  const response = await large.handler(request());
  assert.equal(response.status, 502);
  assert.equal((await response.json()).error.code, 'model_reply_too_large');
});

test('environment key maps fail closed, opaque service keys are not JWTs, and explicit vision false wins', () => {
  assert.equal(defaultKey('{bad'), '');
  assert.equal(defaultKey('null'), '');
  assert.equal(defaultKey('{"default":{"key":"never stringify"}}'), '');
  assert.equal(defaultKey('{"default":" sb_secret_test "}'), 'sb_secret_test');
  assert.equal(serviceHeaders('sb_secret_test').authorization, undefined);
  assert.equal(serviceHeaders('legacy-jwt-test').authorization, 'Bearer legacy-jwt-test');
  assert.equal(supportsImages('false', 'deepseek-flash'), false);
  assert.equal(supportsImages(undefined, 'deepseek-flash'), true);
  assert.equal(supportsImages('true', 'custom-model'), true);
});
