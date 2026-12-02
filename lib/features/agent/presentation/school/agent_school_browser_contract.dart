import 'dart:convert';

import 'package:flutter/widgets.dart';

import 'agent_school_rendered_grid.dart';
import 'agent_school_structured_data.dart';

/// The school page has no CheckD JavaScript channel and cannot call app tools.
/// Only a user-initiated, read-only extraction returns table text to the page.
abstract interface class AgentSchoolBrowser {
  bool get canExtract;
  String get capabilityNote;
  Future<void> open(Uri url);
  Widget buildView();
  Future<Object?> extract({int? academicYear, int? semester});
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

/// Returns the known timetable entry for a matching school homepage.
Uri? schoolTimetableEntry(Uri? address) {
  if (address == null ||
      address.scheme != 'https' ||
      address.host != 'jwx.gzmtu.edu.cn' ||
      (address.hasPort && address.port != 443) ||
      address.userInfo.isNotEmpty ||
      address.hasQuery ||
      address.hasFragment ||
      !const {'', '/', '/jwglxt', '/jwglxt/'}.contains(address.path)) {
    return null;
  }
  return Uri.https(
    address.host,
    '/jwglxt/kbcx/xskbcxMobile_cxTimeTableIndex.html',
    const {'_refluxos': 'a10'},
  );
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
const agentSchoolExtractionScript =
    '$_agentSchoolExtractionCore($agentSchoolRenderedGridFunction, $agentSchoolStructuredDataFunction)';

const _agentSchoolExtractionCore = r'''
((readRenderedGrid, readStructuredData) => {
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
  const blockSeparators = new Set(['BR', 'DIV', 'P', 'LI', 'DT', 'DD']);
  const signInFields = 'input[type="password"],input[autocomplete~="one-time-code" i],' +
    'input[autocomplete~="current-password" i],input[autocomplete~="new-password" i],' +
    'input[name="otp" i],input[id="otp" i],input[name="captcha" i],input[id="captcha" i],' +
    'input[placeholder*="验证码"],input[aria-label*="验证码"],' +
    'input[placeholder*="verification code" i],input[aria-label*="verification code" i]';

  // Some school pages replace Array.prototype.some/filter with incompatible
  // versions. Keep iteration local rather than changing the page's prototypes.
  const any = (items, predicate) => {
    for (let i = 0; i < items.length; i++) {
      if (i in items && predicate(items[i], i, items)) return true;
    }
    return false;
  };
  const filterItems = (items, predicate) => {
    const result = [];
    for (let i = 0; i < items.length; i++) {
      if (i in items && predicate(items[i], i, items)) result.push(items[i]);
    }
    return result;
  };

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
        return blockSeparators.has(node.tagName) ? NodeFilter.FILTER_ACCEPT : NodeFilter.FILTER_SKIP;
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
    if (any([...doc.querySelectorAll(signInFields)], visible)) continue;
    allowed.set(doc, entry.parent);
    if (depth >= 3) continue;
    for (const frame of doc.querySelectorAll('iframe,frame')) {
      if (documents.length >= 12 || frameBudget <= 0) break;
      frameBudget--;
      if (!visible(frame)) continue;
      try {
        const child = frame.contentDocument;
        const childUrl = child?.location;
        const inheritedDocument = childUrl?.href === 'about:blank' ||
          childUrl?.href === 'about:srcdoc';
        if ((childUrl?.protocol === 'https:' && childUrl.origin === origin) ||
            (inheritedDocument && child.defaultView?.origin === origin)) {
          documents.push({doc: child, parent: doc, depth: depth + 1});
        }
      } catch (_) {
        // The frame may have navigated while its document was inspected.
      }
    }
  }

  const weekday = /^(?:(?:星期|周|礼拜)\s*)?([一二三四五六日天])(?=$|\s|[（(]|\d)|^(mon|tue|wed|thu|fri|sat|sun)(?:sday|nesday|rsday|day)?(?=$|\s|[（(])/i;
  const period = /(?:第\s*|^|[\s(（])([一二三四五六七八九十\d]+)(?:\s*[-–—~～至]\s*[一二三四五六七八九十\d]+)?\s*[节節]|\b\d{1,2}:\d{2}\s*[-－—–~～至]\s*\d{1,2}:\d{2}\b/i;
  const personal = /^(?:学生姓名|(?:学生)?学号|账号|帐号|身份证号|手机号)(?:$|\s|[:：])|(?:姓名|学号|账号|帐号|身份证号|手机号)\s*[:：]/;
  const isPersonalRow = cells => any(cells, cell => personal.test(cell));
  const courseHeader = /^(?:课程(?:名称|名|信息)?|课表信息|科目(?:名称)?|course(?: name)?|subject)$/i;
  const dayHeader = /^(?:星期|周几|weekday|day(?: of the week)?)$/i;
  const periodHeader = /^(?:节次|课节|上课时间|时间段?|课程节次|授课节次|period|time(?: slot)?)$/i;
  const semanticLabel = value => {
    const label = value.normalize('NFKC');
    return /^[\u3400-\u9fff\s]+$/.test(label) ? label.replace(/\s+/g, '') : label;
  };
  const semesterPattern = /20\d{2}\s*[-－—–−/至]\s*20\d{2}\s*(?:学年\s*)?(?:[-－—–−/]\s*)?(?:第\s*)?(?:[一二12]\s*学期|[12](?!\d))/g;
  const termText = new Set();
  const addTerm = text => {
    for (const term of text.match(semesterPattern) || []) termText.add('学期：' + term);
  };
  const readRow = row => {
    const cells = filterItems([...row.querySelectorAll(cellSelector)],
      cell => cell.closest(rowSelector) === row);
    return {
      cells: cells.slice(0, maxCells).map(cell => ({
        text: clean(cell),
        width: cell.colSpan || 1,
        height: cell.rowSpan === 0 ? maxRows : cell.rowSpan || 1,
      })),
      truncated: cells.length > maxCells,
    };
  };

  const timetableHeader = (table, sample) => {
    const labels = sample.map(({cells}) => {
      const values = cells.map(cell => cell.text);
      return isPersonalRow(values) ? [] : values.map(semanticLabel);
    });
    if (filterItems(labels, row => any(row, Boolean)).length < 2) return -1;
    const axes = labels.map(row => {
      const days = filterItems(row.map(value => value.match(weekday)), Boolean);
      return new Set(days.map(match => (match[1] || match[2]).toLowerCase().replace('天', '日'))).size;
    });
    const fields = labels.flat();
    if (!any(fields, value => periodHeader.test(value) || period.test(value))) return -1;
    const grid = axes.findIndex(days => days >= 3);
    if (grid !== -1) return grid;
    const firstDay = axes.findIndex(days => days > 0);
    const list = labels.findIndex(row => any(row, value => courseHeader.test(value)));
    if (list !== -1 && (firstDay !== -1 || any(fields, value => dayHeader.test(value)))) {
      return list;
    }
    const label = [table.id, table.getAttribute('class'), table.getAttribute('aria-label'),
      table.querySelector('caption') ? clean(table.querySelector('caption')) : ''].join(' ');
    return /课表|课程表|timetable|course[-_ ]?table|\bkbtable\b/i.test(label) ? firstDay : -1;
  };

  const alignRow = ({cells}, pending) => {
    const values = [];
    for (let column = 0; column < maxCells; column++) {
      if (pending[column] > 0) {
        values[column] = '';
        pending[column]--;
      }
    }
    let column = 0;
    for (const cell of cells) {
      while (column < maxCells && values[column] !== undefined) column++;
      if (column + cell.width > maxCells) truncated = true;
      if (column >= maxCells) break;
      values[column] = cell.text;
      const end = Math.min(maxCells, column + cell.width);
      for (let offset = column; offset < end; offset++) {
        values[offset] ??= '';
        pending[offset] = Math.max(pending[offset], cell.height - 1);
      }
      column = end;
    }
    return values;
  };

  const sections = [];
  const termDocuments = new Set();
  const addSection = (doc, lines) => {
    if (!lines.length) return;
    sections.push(lines.join('\n'));
    for (let at = doc; at; at = allowed.get(at)) termDocuments.add(at);
  };
  let characters = 0;
  extraction: for (const doc of allowed.keys()) {
    const countBefore = sections.length;
    const mobileTimetable = /\/kbcx\/xskbcxMobile_cxTimeTableIndex\.html$/i.test(doc.location.pathname);
    if (mobileTimetable && sections.length < maxTables) {
      const structured = readStructuredData(doc, maxRows);
      if (structured) {
        addSection(doc, structured.lines);
        characters += structured.lines.join('\n').length;
        truncated ||= structured.truncated;
        if (characters >= maxText) break extraction;
        continue;
      }
    }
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
      const header = timetableHeader(table, sample);
      if (header < 0) continue;
      for (const banner of sample.slice(0, header)) {
        for (const cell of banner.cells) addTerm(cell.text);
      }
      if (sections.length >= maxTables) {
        truncated = true;
        break extraction;
      }
      if (rows.length > maxRows) truncated = true;
      const lines = [];
      const pending = Array(maxCells).fill(0);
      let rowGroup;
      for (let index = header; index < Math.min(maxRows, rows.length); index++) {
        const row = sample[index] ?? readRow(rows[index]);
        if (rows[index].parentElement !== rowGroup) {
          pending.fill(0);
          rowGroup = rows[index].parentElement;
        }
        const values = alignRow(row, pending);
        if (isPersonalRow(values)) continue;
        if (row.truncated) truncated = true;
        if (!any(values, Boolean)) continue;
        const line = (index === header ? values.map(semanticLabel) : values).join('\t');
        lines.push(line.slice(0, maxText - characters));
        characters += line.length + 1;
        if (characters > maxText) {
          truncated = true;
          break;
        }
      }
      addSection(doc, lines);
      if (characters >= maxText) break extraction;
    }

    if (sections.length === countBefore && mobileTimetable && sections.length < maxTables) {
      const grid = readRenderedGrid(doc, {visible, clean, weekday, maxRows, any, filterItems});
      if (grid) {
        addSection(doc, grid.lines);
        characters += grid.lines.join('\n').length;
        truncated ||= grid.truncated;
        if (characters >= maxText) break extraction;
      }
    }
  }
  const date = String.raw`20\d{2}(?:[-/.]\d{1,2}[-/.]\d{1,2}|\s*年\s*\d{1,2}\s*月\s*\d{1,2}\s*日?)`;
  const termDates = new RegExp(
    String.raw`(?:学期|教学周)(?:起止日期|起止|日期|时间)\s*[:：]?\s*${date}\s*(?:至|~|～|—|–|－|-)\s*${date}`, 'g');
  const findSelectedTerm = doc => {
    const years = new Set();
    const semesters = new Set();
    const combined = new Set();
    const yearPattern = /^(20\d{2})\s*[-－—–−/至]\s*(20\d{2})(?:\s*学年)?$/;
    const numberPattern = /^(?:第\s*)?([一二12])(?:\s*学期)?$/;
    for (const select of [...doc.querySelectorAll('select')].slice(0, 36)) {
      if (select.multiple || !visible(select)) continue;
      const labels = filterItems([
        select.id, select.getAttribute('name'), select.getAttribute('aria-label'),
        ...[...select.labels].map(clean),
      ], Boolean).map(label => label.replace(/[:：\s]+$/g, '').trim().toLowerCase());
      const isYear = any(labels, label => label === '学年' || label === 'xnm');
      const isTerm = any(labels, label => label === '学期' || label === 'xqm');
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
      addTerm(text);
      for (const dates of text.match(termDates) || []) termText.add(dates);
    }
  }
  const captions = [...termText].slice(0, 8);
  const text = [...captions, ...sections].join('\n\n');
  return JSON.stringify({text: text.slice(0, maxText), truncated: truncated || text.length > maxText});
})
''';
