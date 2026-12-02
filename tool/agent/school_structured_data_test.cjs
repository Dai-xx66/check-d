const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const helperPath = path.join(__dirname, '../../lib/features/agent/presentation/school/agent_school_structured_data.dart');
const source = fs.readFileSync(helperPath, 'utf8');
const match = source.match(/const agentSchoolStructuredDataFunction = r'''([\s\S]*?)'''/);
assert.ok(match, 'Structured timetable helper exists');
const extract = vm.runInThisContext('(' + match[1] + ')');

function fixture() {
  const first = {kcmc: '合成数学', xqj: 1, jcs: '1-2', zcd: '1-16周', cdmc: 'A101', xm: '张老师', password: 'PRIVATE_SENTINEL'};
  const alternate = {...first, zcd: '单周', cdmc: 'B201'};
  return {
    location: {protocol: 'https:', hostname: 'jwx.gzmtu.edu.cn', pathname: '/jwglxt/kbcx/xskbcxMobile_cxTimeTableIndex.html'},
    defaultView: {
      kblx_str: '2',
      courseTable: [[[first, alternate, first]]],
      courseType: [[{index: '1', name: '08:10'}, 1], [{index: '2', name: '09:05'}, 1]],
      sksj: [{jcmc: '1', qssj: '08:10:00', jssj: '08:55:00'}],
    },
    querySelector(selector) {
      return {'#xnm_hide': {value: '2026'}, '#xqm_hide': {value: '3'}}[selector] || null;
    },
  };
}

test('extracts distinct semester meetings, periods, weeks, and explicit times', () => {
  const result = extract(fixture(), 400);
  const text = result.lines.join('\n');
  assert.match(text, /2026-2027学年第1学期/);
  assert.match(text, /学期代码：3/);
  assert.match(text, /1-16周/);
  assert.match(text, /单周/);
  assert.match(text, /08:10-08:55/);
  assert.equal((text.match(/合成数学/g) || []).length, 2);
  assert.doesNotMatch(text, /invalid|PRIVATE_SENTINEL/);
  assert.equal(result.truncated, false);
});

test('flags malformed named records and truncated nested arrays as incomplete', () => {
  const bad = fixture();
  bad.defaultView.courseTable[0].push([{kcmc: 'invalid', xqj: 0, jcs: '2-3'}]);
  const result = extract(bad, 400);
  assert.equal(result.truncated, true);
  assert.doesNotMatch(result.lines.join('\n'), /invalid/);
  const tooMany = fixture();
  tooMany.defaultView.courseTable[0][0] = Array(5).fill(tooMany.defaultView.courseTable[0][0][0]);
  assert.equal(extract(tooMany, 4).truncated, true);
  const extraDays = fixture();
  extraDays.defaultView.courseTable = Array(8).fill(extraDays.defaultView.courseTable[0]);
  assert.equal(extract(extraDays, 400).truncated, true);
  const emptyPadding = fixture();
  emptyPadding.defaultView.courseTable = [...emptyPadding.defaultView.courseTable, [], [], [], [], [], [], []];
  assert.equal(extract(emptyPadding, 400).truncated, false);
  const missingName = fixture();
  missingName.defaultView.courseTable[0].push([{xqj: 2, jcs: '3-4', zcd: '1-16周'}]);
  assert.equal(extract(missingName, 400).truncated, true);
});

test('refuses weekly view, unrelated origin, invalid entries and limits output', () => {
  const doc = fixture();
  doc.defaultView.kblx_str = '1';
  assert.equal(extract(doc, 400), null);
  doc.defaultView.kblx_str = '2';
  doc.location.hostname = 'other.example';
  assert.equal(extract(doc, 400), null);
  doc.location.hostname = 'jwx.gzmtu.edu.cn';
  assert.equal(extract(doc, 2).truncated, true);
  doc.defaultView.courseTable = [[[ {kcmc: '账号：PRIVATE_SENTINEL', xqj: 1, jcs: '1-2'} ]]];
  assert.equal(extract(doc, 400), null);
});
