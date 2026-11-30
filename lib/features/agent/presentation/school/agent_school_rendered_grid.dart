/// Reads visible course cards on the known mobile timetable page after the
/// structured table reader misses. Keeps the visible time axis and associates
/// cards with labelled periods without inventing missing end times or weeks.
const agentSchoolRenderedGridFunction = r'''
(doc, {visible, clean, weekday, maxRows, any, filterItems}) => {
  const markers = 'div,span,li,p,th,td,a,strong,small,label,[role="columnheader"],[role="rowheader"]';
  const courseElements = 'article,div,li,section,a,td,[role="gridcell"]';
  const controls = 'input,textarea,select,button,[contenteditable]:not([contenteditable="false"])';
  const chineseDay = '一二三四五六日';
  const englishDay = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];
  const titleWithDate = /^(?:(?:星期|周|礼拜)\s*)?[一二三四五六日天](?:\s*\(?\d{1,2}(?:[./-]\d{1,2}|月\d{1,2}日|日)?\)?)?$/;
  const periodNumber = /^(?:第\s*)?(\d{1,2})(?:\s*[节節])?(?:[\s/|]+(?:[01]?\d|2[0-3]):[0-5]\d(?:\s*[-—–~～至]\s*(?:[01]?\d|2[0-3]):[0-5]\d)?)?$/;
  const clockLabel = /^([01]?\d|2[0-3]):([0-5]\d)(?:\s*[-—–~～至]\s*(?:[01]?\d|2[0-3]):[0-5]\d)?$/;
  const privateLabel = /(?:学号|学生姓名|账号|帐号|密码|验证码|身份证|手机号|个人资料|个人信息)/;
  const cardClass = /(?:^|\s)(?:course|lesson|curriculum|schedule|kb)(?:[-_]?(?:card|item|block|cell))?(?:\s|$)/i;
  const maxNodes = 2600;
  const nodes = doc.querySelectorAll(markers);
  if (nodes.length > maxNodes || maxRows < 2) return null;

  const dayMarkers = [];
  const timeMarkers = [];
  for (const element of [...nodes].reverse()) {
    if (element.closest(controls) || !visible(element)) continue;
    const rect = element.getBoundingClientRect();
    if (rect.width < 3 || rect.width > 260 || rect.height < 5 || rect.height > 84) continue;
    const label = clean(element).normalize('NFKC');
    if (label.length > 32) continue;
    const point = {element, rect, x: rect.left + rect.width / 2, y: rect.top + rect.height / 2};
    const match = label.match(weekday);
    const dayText = match?.[1];
    const english = match?.[2]?.toLowerCase();
    const day = dayText ? chineseDay.indexOf(dayText.replace('天', '日')) : englishDay.indexOf(english);
    if (day >= 0 && (english || titleWithDate.test(label))) {
      if (!any(dayMarkers, item => item.day === day && element.contains(item.element))) {
        dayMarkers.push({...point, day});
      }
      continue;
    }
    const period = label.match(periodNumber);
    const clock = label.match(clockLabel);
    const value = period ? Number(period[1]) : clock ? Number(clock[1]) * 60 + Number(clock[2]) : -1;
    if (value < 0 || (period && (value < 1 || value > 30))) continue;
    const kind = period ? 'period' : 'clock';
    if (!any(timeMarkers, item => item.kind === kind && item.value === value && element.contains(item.element))) {
      timeMarkers.push({...point, kind, value, label});
    }
  }

  const weekRows = [];
  const seen = new Set();
  for (const anchor of dayMarkers) {
    const row = filterItems(dayMarkers, item => Math.abs(item.y - anchor.y) <= 9)
      .sort((a, b) => a.x - b.x);
    if (row.length !== 7 || seen.has(row[0].element)) continue;
    if (any(row, (item, i) => i > 0 && item.day !== (row[i - 1].day + 1) % 7)) continue;
    const gaps = row.slice(1).map((item, i) => item.x - row[i].x);
    const step = (row[6].x - row[0].x) / 6;
    if (step < 15 || any(gaps, gap => gap < step * 0.7 || gap > step * 1.3)) continue;
    seen.add(row[0].element);
    const edges = [row[0].x - step / 2, ...row.slice(1).map((item, i) => (row[i].x + item.x) / 2), row[6].x + step / 2];
    weekRows.push({row, edges, step, bottom: Math.max(...row.map(item => item.rect.bottom))});
  }
  if (weekRows.length !== 1) return null;
  const {row, edges, step, bottom} = weekRows[0];

  const timeAxis = kind => {
    const leftLabels = filterItems(timeMarkers, item => item.kind === kind && item.rect.right <= edges[0] + 4 && item.y > bottom);
    if (leftLabels.length < 3) return null;
    leftLabels.sort((a, b) => a.y - b.y);
    const labelX = leftLabels[0].x;
    const axis = filterItems(leftLabels, item => Math.abs(item.x - labelX) <= 14);
    if (axis.length < 3 || any(axis, (item, i) => i > 0 && (item.y - axis[i - 1].y < 10 || item.value <= axis[i - 1].value))) return null;
    const gaps = axis.slice(1).map((item, i) => item.y - axis[i].y);
    const sorted = [...gaps].sort((a, b) => a - b);
    const interval = sorted[Math.floor(sorted.length / 2)];
    if (axis[0].y - bottom > interval * 1.75 || any(gaps, gap => gap > interval * 3)) return null;
    return {
      kind, items: axis, interval,
      top: Math.max(bottom, axis[0].rect.top - interval * 0.5),
      bottom: axis[axis.length - 1].rect.bottom + interval * 0.5,
    };
  };
  const axis = timeAxis('period') || timeAxis('clock');
  if (!axis) return null;

  const cards = [];
  const courseNodes = doc.querySelectorAll(courseElements);
  if (courseNodes.length > maxNodes) return null;
  for (const element of [...courseNodes].reverse()) {
    if (element.closest(controls) || !visible(element)) continue;
    const bounds = element.getBoundingClientRect();
    if (bounds.width < step * 0.38 || bounds.width > step * 1.06 ||
        bounds.height < 15 || bounds.top < axis.top - 5 || bounds.bottom > axis.bottom + 5) continue;
    const center = bounds.left + bounds.width / 2;
    const day = edges.findIndex((edge, i) => i > 0 && center >= edges[i - 1] && center < edge) - 1;
    if (day < 0 || bounds.left < edges[day] - 4 || bounds.right > edges[day + 1] + 4) continue;
    if (any(cards, card => element.contains(card.element))) continue;

    const text = clean(element).replace(/\s+/g, ' ').trim();
    if (text.length < 2 || text.length > 500 || privateLabel.test(text) ||
        !/[\p{L}]/u.test(text) || /^(?:上午|下午|晚上|课表|课程表|无课|第\d+节)$/.test(text)) continue;
    const declared = cardClass.test(element.getAttribute('class') || '');
    if (!declared) {
      // Schools also render plain coloured DIVs containing only a course name
      // and room. The verified grid and card bounds supply their structure.
      const background = doc.defaultView.getComputedStyle(element).backgroundColor;
      if (background === 'transparent' || /^rgba\([^)]*,\s*0\)$/.test(background)) continue;
    }
    const periods = axis.kind === 'period' ? filterItems(axis.items,
      item => item.y > bounds.top + 2 && item.y < bounds.bottom - 2)
      .map(item => item.value) : [];
    cards.push({element, text, periods, day: row[day].day, left: bounds.left, top: bounds.top});
  }
  if (!cards.length) return null;
  cards.sort((a, b) => a.day - b.day || a.top - b.top || a.left - b.left);
  const clockText = label => label.match(/(?:[01]?\d|2[0-3]):[0-5]\d(?:\s*[-—–~～至]\s*(?:[01]?\d|2[0-3]):[0-5]\d)?/)?.[0] || '';
  const axisLines = axis.items.map(item => {
    if (axis.kind === 'clock') return item.label;
    const nearby = filterItems(timeMarkers, marker => marker.kind === 'clock' &&
      marker.rect.right <= edges[0] + 4 && Math.abs(marker.y - item.y) < axis.interval * 0.45);
    const time = clockText(item.label) || (nearby.length === 1 ? nearby[0].label : '');
    return `第${item.value}节${time ? '\t' + time : ''}`;
  });
  const heading = axis.kind === 'period' ? '课表左侧节次时间（保留页面原文）' : '课表左侧时间（保留页面原文）';
  const header = [heading, ...axisLines, '星期\t对应节次（按课表行对齐）\t课程信息'];
  const limit = Math.max(0, maxRows - header.length);
  const rows = cards.slice(0, limit).map(card =>
    `星期${chineseDay[card.day]}\t${card.periods.length ? '第' + card.periods.join('、') + '节' : ''}\t${card.text}`);
  return {lines: [...header, ...rows], truncated: cards.length > limit};
}
''';
