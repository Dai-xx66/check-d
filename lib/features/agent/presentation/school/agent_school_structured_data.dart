/// Reads the school's already-loaded semester timetable from its page state.
/// This function never makes a request or reads authentication data.
const agentSchoolStructuredDataFunction = r'''
(doc, maxRows) => {
  const view = doc.defaultView;
  if (!view || doc.location.protocol !== 'https:' ||
      doc.location.hostname !== 'jwx.gzmtu.edu.cn' ||
      !/\/jwglxt\/kbcx\/xskbcxMobile_cxTimeTableIndex\.html$/i.test(doc.location.pathname) ||
      String(view.kblx_str) !== '2' || !Array.isArray(view.courseTable)) return null;

  const value = (input, limit = 160) => {
    if (typeof input !== 'string' && typeof input !== 'number') return '';
    const text = String(input).replace(/[\t\r\n]+/g, ' ').trim();
    if (!text || text.length > limit ||
        /学号|身份证|手机号|密码|验证码|账号|帐号/.test(text)) return '';
    return text;
  };
  const lines = [];
  const year = value(doc.querySelector('#xnm_hide')?.value, 9);
  const term = value(doc.querySelector('#xqm_hide')?.value, 12);
  if (/^20\d{2}$/.test(year)) {
    const semester = term === '3' ? '第1学期' : term === '12' ? '第2学期' : '';
    lines.push(`学年：${year}-${Number(year) + 1}学年${semester}`);
  }
  if (/^\d{1,2}$/.test(term)) lines.push(`学期代码：${term}`);

  const rows = [];
  const seen = new Set();
  let truncated = false;
  // Ignore empty padding, but never silently drop a populated record beyond a
  // defensive slice. A duplicate beyond the bound also marks the result as
  // incomplete: proving its equivalence would require reading the excess data.
  const populated = (item, depth = 3) => {
    if (Array.isArray(item)) {
      if (!depth) return item.length > 0;
      for (const child of item) if (populated(child, depth - 1)) return true;
      return false;
    }
    if (!item || typeof item !== 'object') return item != null && String(item).trim() !== '';
    for (const key of ['kcmc', 'xqj', 'jcs', 'zcd', 'cdmc', 'xm']) {
      if (item[key] != null && String(item[key]).trim() !== '') return true;
    }
    return false;
  };
  for (const day of view.courseTable.slice(7)) if (populated(day)) truncated = true;
  for (const day of view.courseTable.slice(0, 7)) {
    if (!Array.isArray(day)) { if (populated(day)) truncated = true; continue; }
    for (const slot of day.slice(30)) if (populated(slot)) truncated = true;
    for (const slot of day.slice(0, 30)) {
      if (!Array.isArray(slot)) { if (populated(slot)) truncated = true; continue; }
      for (const course of slot.slice(maxRows)) if (populated(course)) truncated = true;
      for (const course of slot.slice(0, maxRows)) {
        if (!course || typeof course !== 'object') continue;
        const name = value(course.kcmc);
        const weekday = value(course.xqj, 1);
        const periods = value(course.jcs, 12);
        const weeks = value(course.zcd, 120);
        const room = value(course.cdmc);
        const teacher = value(course.xm);
        if (!name || !/^[1-7]$/.test(weekday) ||
            !/^\d{1,2}(?:\s*[-–—~～至]\s*\d{1,2})?$/.test(periods)) {
          // A malformed named record must never disappear while the result is
          // advertised as complete. Do not expose its original content.
          if (populated(course)) truncated = true;
          continue;
        }
        const fields = [weekday, periods, weeks, name, room, teacher];
        const key = JSON.stringify(fields);
        if (seen.has(key)) continue;
        seen.add(key);
        if (rows.length >= maxRows - 1) {
          truncated = true;
          break;
        }
        rows.push(fields.join('\t'));
      }
    }
  }
  if (!rows.length) return null;

  const timeRows = [];
  if (Array.isArray(view.sksj)) {
    for (const period of view.sksj.slice(0, 30)) {
      const label = value(period?.jcmc, 20);
      const start = value(period?.qssj, 12).match(/^(\d{1,2}:\d{2})(?::\d{2})?$/)?.[1];
      const end = value(period?.jssj, 12).match(/^(\d{1,2}:\d{2})(?::\d{2})?$/)?.[1];
      if (label && start && end) timeRows.push(`${label}节 ${start}-${end}`);
    }
  }
  if (!timeRows.length && Array.isArray(view.courseType)) {
    for (const period of view.courseType.slice(0, 30)) {
      const item = Array.isArray(period) ? period[0] : null;
      const label = value(item?.index, 20);
      const start = value(item?.name, 12);
      if (label && /^\d{1,2}:\d{2}$/.test(start)) timeRows.push(`${label} ${start}`);
    }
  }
  if (timeRows.length) lines.push(`节次时间：${timeRows.join('；')}`);
  lines.push('星期\t节次\t周次\t课程名称\t教室\t教师', ...rows);
  return {lines, truncated};
}
''';
