import 'dart:convert';

import 'package:flutter/widgets.dart';

/// The school page has no CheckD JavaScript channel and cannot call app tools.
/// Only a user-initiated, read-only extraction returns table text to the page.
abstract interface class AgentSchoolBrowser {
  bool get canExtract;
  String get capabilityNote;
  Future<void> open(Uri url);
  Widget buildView();
  Future<Object?> extract();
  void dispose();
}

typedef AgentSchoolBrowserFactory = AgentSchoolBrowser Function();

Uri validateSchoolUrl(String value) {
  final uri = Uri.tryParse(value.trim());
  final host = uri?.host.toLowerCase() ?? '';
  if (uri == null ||
      uri.scheme != 'https' ||
      host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.hasPort && uri.port != 443) ||
      !host.contains('.') ||
      host.contains(':') ||
      RegExp(r'^[0-9.]+$').hasMatch(host) ||
      host.endsWith('.') ||
      const [
        '.localhost',
        '.local',
        '.internal',
        '.test',
        '.invalid',
      ].any(host.endsWith)) {
    throw const FormatException('请输入学校公开网站的HTTPS地址；不支持本机、内网IP或带账号密码的地址。');
  }
  return uri;
}

({String text, bool truncated}) decodeSchoolExtraction(Object? result) {
  Object? decoded = result;
  for (var i = 0; i < 3 && decoded is String; i++) {
    try {
      decoded = jsonDecode(decoded);
    } catch (_) {
      throw const FormatException('网页未返回可读课表。请进入课表页后重试，或使用截图/文件导入。');
    }
  }
  if (decoded is! Map || decoded['text'] is! String) {
    throw const FormatException('网页未返回可读课表。请使用截图、课表文件或粘贴文本。');
  }
  final text = (decoded['text'] as String).trim();
  if (text.isEmpty) {
    throw const FormatException('当前页没有可见的表格课表。Canvas、图片或跨域框架课表请截图或导出文件后添加。');
  }
  return (
    text: text.length > 60000 ? text.substring(0, 60000) : text,
    truncated: decoded['truncated'] == true || text.length > 60000,
  );
}

/// Reads timetable grids in rendered HTTPS documents from the current origin.
/// Sign-in frames, controls, hidden content, cookies and browser storage are
/// excluded. Only matching term captions/headings accompany the timetable.
const agentSchoolExtractionScript = r'''
(() => {
  if (location.protocol !== 'https:') return JSON.stringify({text: ''});
  const origin = location.origin;
  const maxText = 60000;
  const maxTables = 20;
  const maxRows = 400;
  const maxCells = 32;
  const tableSelector = 'table,[role="grid"],[role="table"]';
  const rowSelector = 'tr,[role="row"]';
  const cellSelector = 'th,td,[role="cell"],[role="gridcell"],[role="columnheader"],[role="rowheader"]';
  const excluded = 'input,textarea,select,button,[contenteditable]:not([contenteditable="false"]),' +
    'script,style,noscript,template,iframe,frame,object,embed,' + tableSelector;
  const signInFields = 'input[type="password"],input[autocomplete~="one-time-code" i],' +
    'input[autocomplete~="current-password" i],input[autocomplete~="new-password" i],' +
    'input[name="otp" i],input[id="otp" i],input[name="captcha" i],input[id="captcha" i],' +
    'input[placeholder*="验证码"],input[aria-label*="验证码"],' +
    'input[placeholder*="verification code" i],input[aria-label*="verification code" i]';

  const visible = element => {
    const view = element.ownerDocument.defaultView;
    if (!view || element.getClientRects().length === 0) return false;
    for (let node = element; node; node = node.parentElement) {
      if (node.hidden || node.inert || node.getAttribute('aria-hidden') === 'true') return false;
      const style = view.getComputedStyle(node);
      if (style.display === 'none' || style.visibility !== 'visible' ||
          style.opacity === '0' || style.contentVisibility === 'hidden') return false;
    }
    return true;
  };
  let truncated = false;
  const clean = element => {
    if (!visible(element) || element.matches(excluded)) return '';
    const walker = element.ownerDocument.createTreeWalker(element,
      NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, node => {
        if (node.nodeType === Node.TEXT_NODE) return NodeFilter.FILTER_ACCEPT;
        if (node.matches(excluded) || !visible(node)) return NodeFilter.FILTER_REJECT;
        return node.tagName === 'BR' ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
      });
    let text = '';
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const part = node.nodeType === Node.TEXT_NODE ? node.nodeValue : ' ';
      if (text.length + part.length > maxText) {
        text += part.slice(0, maxText - text.length);
        truncated = true;
        break;
      }
      text += part;
    }
    return text.replace(/\s+/g, ' ').trim();
  };

  // contentDocument is null for cross-origin/sandboxed frames. Check the
  // document's actual origin as the frame URL may have redirected.
  const documents = [{doc: document, parent: null, depth: 0}];
  const allowed = new Map();
  let frameBudget = 40;
  for (const entry of documents) {
    const {doc, depth} = entry;
    if ([...doc.querySelectorAll(signInFields)].some(visible)) continue;
    allowed.set(doc, entry.parent);
    if (depth >= 3) continue;
    for (const frame of doc.querySelectorAll('iframe,frame')) {
      if (documents.length >= 12 || frameBudget <= 0) break;
      frameBudget--;
      if (!visible(frame)) continue;
      try {
        const child = frame.contentDocument;
        if (child?.location?.protocol === 'https:' && child.location.origin === origin) {
          documents.push({doc: child, parent: doc, depth: depth + 1});
        }
      } catch (_) {
        // The frame may have navigated while its document was inspected.
      }
    }
  }

  const weekday = /^(?:(?:星期|周|礼拜)\s*)?([一二三四五六日天])(?=$|\s|[（(]|\d)|^(mon|tue|wed|thu|fri|sat|sun)(?:sday|nesday|rsday|day)?(?=$|\s|[（(])/i;
  const period = /第\s*[一二三四五六七八九十\d]+(?:\s*[-–—~～至]\s*[一二三四五六七八九十\d]+)?\s*[节節]|\b\d{1,2}:\d{2}\s*[-－—–~～至]\s*\d{1,2}:\d{2}\b/i;
  const personal = /^(?:(?:学生姓名|(?:学生)?学号|账号|帐号|身份证号|手机号)(?:$|\s|[:：])|姓名\s*[:：])/;
  const isPersonalRow = cells => cells.some(cell => personal.test(cell));
  const courseHeader = /^(?:课程(?:名称|名)?|科目(?:名称)?|course(?: name)?|subject)$/i;
  const dayHeader = /^(?:星期|周几|weekday|day(?: of the week)?)$/i;
  const periodHeader = /^(?:节次|课节|上课时间|时间段|授课节次|period|time(?: slot)?)$/i;
  const readRow = row => {
    const cells = [...row.querySelectorAll(cellSelector)]
      .filter(cell => cell.closest(rowSelector) === row);
    return {
      values: cells.slice(0, maxCells).map(clean),
      truncated: cells.length > maxCells,
    };
  };

  const isTimetable = (table, sample) => {
    if (sample.length < 2) return false;
    const axis = Math.max(0, ...sample.map(row => {
      const days = new Set();
      for (const value of row) {
        const match = value.match(weekday);
        if (match) days.add((match[1] || match[2]).toLowerCase().replace('天', '日'));
      }
      return days.size;
    }));
    const fields = sample.flat();
    const hasPeriods = fields.some(value => periodHeader.test(value) || period.test(value));
    if (axis >= 3 && hasPeriods) return true;
    if (fields.some(value => courseHeader.test(value)) &&
        (axis > 0 || fields.some(value => dayHeader.test(value))) && hasPeriods) return true;
    const label = [table.id, table.getAttribute('class'), table.getAttribute('aria-label'),
      table.querySelector('caption') ? clean(table.querySelector('caption')) : ''].join(' ');
    return axis > 0 && hasPeriods && /课表|课程表|timetable|course[-_ ]?table|\bkbtable\b/i.test(label);
  };

  const sections = [];
  const termDocuments = new Set();
  let characters = 0;
  extraction: for (const doc of allowed.keys()) {
    const tables = [...doc.querySelectorAll(tableSelector)].slice(0, 60);
    // A layout table can wrap the real grid. Use only rows owned by each table.
    for (const table of tables) {
      if (!visible(table)) continue;
      const rows = [];
      for (const row of table.querySelectorAll(rowSelector)) {
        if (row.closest(tableSelector) !== table || !visible(row)) continue;
        rows.push(row);
        if (rows.length > maxRows) break;
      }
      const sample = rows.slice(0, 12).map(readRow);
      if (!isTimetable(table, sample.map(row => row.values)
          .filter(values => values.some(Boolean) && !isPersonalRow(values)))) continue;
      if (sections.length >= maxTables) {
        truncated = true;
        break extraction;
      }
      if (rows.length > maxRows) truncated = true;
      const lines = [];
      for (let index = 0; index < Math.min(maxRows, rows.length); index++) {
        const {values, truncated: cellsTruncated} = sample[index] ?? readRow(rows[index]);
        if (!values.some(Boolean) || isPersonalRow(values)) continue;
        if (cellsTruncated) truncated = true;
        const line = values.join('\t');
        lines.push(line.slice(0, maxText - characters));
        characters += line.length + 1;
        if (characters > maxText) {
          truncated = true;
          break;
        }
      }
      if (lines.length) {
        sections.push(lines.join('\n'));
        for (let at = doc; at; at = allowed.get(at)) termDocuments.add(at);
      }
      if (characters >= maxText) break extraction;
    }
  }
  const semesterPattern = /20\d{2}\s*[-－—–−/至]\s*20\d{2}\s*(?:学年\s*)?(?:[-－—–−/]\s*)?(?:第\s*)?(?:[一二12]\s*学期|[12](?!\d))/g;
  const date = String.raw`20\d{2}(?:[-/.]\d{1,2}[-/.]\d{1,2}|\s*年\s*\d{1,2}\s*月\s*\d{1,2}\s*日?)`;
  const termDates = new RegExp(
    String.raw`(?:学期|教学周)(?:起止日期|起止|日期|时间)\s*[:：]?\s*${date}\s*(?:至|~|～|—|–|－|-)\s*${date}`, 'g');
  const termText = new Set();
  const findSelectedTerm = doc => {
    const years = new Set();
    const semesters = new Set();
    const combined = new Set();
    const yearPattern = /^(20\d{2})\s*[-－—–−/至]\s*(20\d{2})(?:\s*学年)?$/;
    const numberPattern = /^(?:第\s*)?([一二12])(?:\s*学期)?$/;
    for (const select of [...doc.querySelectorAll('select')].slice(0, 36)) {
      if (select.multiple || !visible(select)) continue;
      const labels = [
        select.id, select.getAttribute('name'), select.getAttribute('aria-label'),
        ...[...select.labels].map(clean),
      ].filter(Boolean).map(label => label.replace(/[:：\s]+$/g, '').trim().toLowerCase());
      const isYear = labels.some(label => label === '学年' || label === 'xnm');
      const isTerm = labels.some(label => label === '学期' || label === 'xqm');
      if (!isYear && !isTerm) continue;
      const selected = select.selectedOptions[0]?.label?.trim() || '';
      const year = isYear && selected.match(yearPattern);
      const number = isTerm && selected.match(numberPattern);
      if (year) years.add(year[1] + '-' + year[2]);
      if (number) semesters.add('一1'.includes(number[1]) ? '1' : '2');
      const full = selected.match(semesterPattern);
      if (full && full.length === 1 && full[0] === selected) combined.add(selected);
    }
    if (years.size === 1 && semesters.size === 1) {
      const [year] = years;
      const [term] = semesters;
      termText.add('学期：' + year + '学年 第' + term + '学期');
    } else if (combined.size === 1) {
      termText.add('学期：' + [...combined][0]);
    }
  };
  let headingBudget = 60;
  for (const doc of termDocuments) {
    findSelectedTerm(doc);
    for (const heading of doc.querySelectorAll('caption,h1,h2,h3,h4,[role="heading"]')) {
      if (headingBudget <= 0) break;
      headingBudget--;
      const text = clean(heading);
      for (const term of text.match(semesterPattern) || []) termText.add('学期：' + term);
      for (const dates of text.match(termDates) || []) termText.add(dates);
    }
  }
  const captions = [...termText].slice(0, 8);
  const text = [...captions, ...sections].join('\n\n');
  return JSON.stringify({text: text.slice(0, maxText), truncated: truncated || text.length > maxText});
})()
''';
