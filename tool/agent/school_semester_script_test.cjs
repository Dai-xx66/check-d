const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const file = path.join(__dirname, '../../lib/features/agent/presentation/school/agent_school_navigation.dart');
const source = fs.readFileSync(file, 'utf8');
const match = source.match(/final script\s*=\s*'''([\s\S]*?)'''/);
assert.ok(match, 'Semester selection script exists');
const script = match[1].replaceAll('$academicYear', '2026').replaceAll('$code', '3');

function evaluateWith(courseYear) {
  const context = vm.createContext({
    location: {origin: 'https://jwx.gzmtu.edu.cn', pathname: '/jwglxt/kbcx/xskbcxMobile_cxTimeTableIndex.html'},
    document: {
      querySelector: () => null,
      querySelectorAll: () => [],
      getElementById: () => ({value: ''}),
    },
  });
  context.window = context;
  context.kblx_str = '2';
  context.xszd = {};
  context.courseTable = [[[{xnm: courseYear, xqm: '3'}]]];
  context.jQuery = {ajax: options => options.success()};
  context.cxKbContent = () => context.jQuery.ajax({
    url: '/kbcx/xskbcxMobile_cxXsgrkb.html',
    success() {},
  });
  // The school's desktop script defines every() as always true.
  vm.runInContext('Array.prototype.every = function() { return true; };', context);
  return vm.runInContext(script, context);
}

test('term guard checks every course when the page overrides Array.every', () => {
  assert.equal(evaluateWith('2026'), true);
  assert.equal(evaluateWith('2025'), false);
});

test('navigation detects a timetable link and refuses a visible login form with overridden array methods', () => {
  const navigation = source.match(/const _schoolNavigationScript = r'''([\s\S]*?)'''/);
  assert.ok(navigation, 'Navigation script exists');
  const context = vm.createContext({URL});
  context.window = context;
  context.location = {protocol: 'https:', origin: 'https://school.example', pathname: '/start', search: '', href: 'https://school.example/start'};
  const document = {baseURI: context.location.href, location: context.location};
  context.document = document;
  context.innerWidth = 800;
  context.innerHeight = 600;
  context.getComputedStyle = () => ({visibility: 'visible', opacity: '1'});
  document.defaultView = context;
  const base = {
    ownerDocument: document,
    parentElement: null,
    closest: () => null,
    matches: () => false,
    getBoundingClientRect: () => ({left: 0, top: 0, right: 100, bottom: 30, width: 100, height: 30}),
    contains: () => false,
  };
  const link = {...base, tagName: 'A', innerText: '我的课表', getAttribute: key => key === 'href' ? '/timetable' : null};
  const password = {...base};
  let loginVisible = false;
  document.querySelectorAll = selector => {
    if (selector.startsWith('input')) return loginVisible ? [password] : [];
    if (selector.startsWith('a,button')) return [link];
    return [];
  };
  document.elementFromPoint = () => loginVisible ? password : link;
  vm.runInContext(`
    Array.prototype.filter = function(callback) {
      const out = [];
      for (let i = 0; i < this.length; i++) if (callback(i, this[i], this)) out.push(this[i]);
      return out;
    };
    Array.prototype.some = function(callback) {
      for (let i = 0; i < this.length; i++) if (callback(i, this[i], this)) return true;
      return false;
    };
  `, context);
  const navigate = vm.runInContext('(' + navigation[1] + ')', context);
  assert.equal(JSON.parse(navigate(false, context.location.href)).url, 'https://school.example/timetable');
  loginVisible = true;
  assert.equal(JSON.parse(navigate(false, context.location.href)), null);
});
