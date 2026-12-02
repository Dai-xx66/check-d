import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'agent_school_browser_contract.dart';

/// Selects an explicitly requested term using the timetable page's own
/// read-only query before running the normal extraction.
Future<void> selectSchoolSemester({
  required Future<Object?> Function(String) evaluate,
  required Future<String?> Function() readLocation,
  required int academicYear,
  required int semester,
}) async {
  if (academicYear < 2000 ||
      academicYear > 2100 ||
      (semester != 1 && semester != 2)) {
    throw const FormatException('请填写有效学年并选择第 1 或第 2 学期。');
  }
  final location = validateSchoolUrl(await readLocation() ?? '');
  if (location.host != 'jwx.gzmtu.edu.cn' ||
      location.path != '/jwglxt/kbcx/xskbcxMobile_cxTimeTableIndex.html') {
    throw const FormatException('请先打开学校的个人课表页面，再选择学年和学期。');
  }
  final code = semester == 1 ? '3' : '12';
  final script =
      '''
(() => {
  if (location.origin !== 'https://jwx.gzmtu.edu.cn' ||
      location.pathname !== '/jwglxt/kbcx/xskbcxMobile_cxTimeTableIndex.html' ||
      document.querySelector('input[type="password"]') ||
      typeof window.cxKbContent !== 'function' || !window.xszd ||
      typeof window.jQuery?.ajax !== 'function') return false;
  const year = document.getElementById('xnm_hide');
  const term = document.getElementById('xqm_hide');
  if (!year || !term) return false;
  const tab = [...document.querySelectorAll('a,button,div,span')].find(
    element => element.children.length === 0 && element.textContent.trim() === '学期课表');
  if (String(window.kblx_str) !== '2') {
    if (!tab) return false;
    tab.click();
  }
  if (String(window.kblx_str) !== '2') return false;
  year.value = '$academicYear';
  term.value = '$code';
  let loaded = false;
  const originalAjax = window.jQuery.ajax;
  window.jQuery.ajax = function(options, ...rest) {
    if (!options || typeof options !== 'object' ||
        !String(options.url || '').endsWith('/kbcx/xskbcxMobile_cxXsgrkb.html')) {
      return originalAjax.call(this, options, ...rest);
    }
    const success = options.success;
    return originalAjax.call(this, {...options, success: function(...args) {
      if (typeof success === 'function') success.apply(this, args);
      loaded = true;
    }}, ...rest);
  };
  try {
    window.cxKbContent({xnm:'$academicYear',xqm:'$code',kblx:'2',doType:'app'}, window.xszd);
  } finally {
    window.jQuery.ajax = originalAjax;
  }
  if (!loaded) return false;
  const rows = (window.courseTable || []).flatMap(day =>
    Array.isArray(day) ? day.flatMap(slot => Array.isArray(slot) ? slot : []) : []);
  if (!rows.length) return false;
  for (const course of rows) {
    if (!course || String(course.xnm) !== '$academicYear' ||
        String(course.xqm) !== '$code') return false;
  }
  return true;
})()
''';
  Object? result = await evaluate(script).timeout(const Duration(seconds: 12));
  for (var i = 0; i < 3 && result is String; i++) {
    try {
      result = jsonDecode(result);
    } on FormatException {
      break;
    }
  }
  if (result != true) {
    throw const FormatException('所选学期没有读到课程，请确认学年、学期及学校网页的登录状态。');
  }
}

Future<Object?> readSchoolTimetable({
  required Future<Object?> Function(String) evaluate,
  required Future<String?> Function() readLocation,
  required Future<void> Function(Uri) navigate,
  required bool Function() isDisposed,
}) async {
  const commandTimeout = Duration(seconds: 4);
  final source = validateSchoolUrl(
    await readLocation().timeout(commandTimeout) ?? '',
  );
  final extractOnSource =
      '(location.origin === ${jsonEncode(source.origin)} ? '
      '$agentSchoolExtractionScript : JSON.stringify({text: ""}))';
  final initial = await evaluate(extractOnSource).timeout(commandTimeout);
  if (_containsTimetable(initial) || isDisposed()) return initial;

  var match = _decodeNavigation(
    await evaluate(
      _navigationScript(source, openDisclosure: true),
    ).timeout(commandTimeout),
  );
  if (match?['openedDisclosure'] == true) {
    match = null;
    final wait = Stopwatch()..start();
    const timeout = Duration(milliseconds: 2500);
    while (!isDisposed() && wait.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      if (isDisposed() || wait.elapsed >= timeout) break;
      try {
        final url = await readLocation().timeout(timeout - wait.elapsed);
        if (isDisposed() || !_sameDocument(url, source)) return initial;
        match = _decodeNavigation(
          await evaluate(
            _navigationScript(source),
          ).timeout(timeout - wait.elapsed),
        );
        if (match != null) break;
      } on TimeoutException {
        break;
      } on PlatformException {
        // The underlying view may be between documents.
        continue;
      }
    }
  }

  final destination = _visibleTimetableDestination(match, source);
  final activated = match?['activatedTimetable'] == true;
  if (isDisposed()) return initial;
  if (destination != null) {
    // A native menu click may already have begun same-origin navigation.
    // Do not issue a second navigation if the document has changed.
    final current = await readLocation().timeout(commandTimeout);
    if (isDisposed()) return initial;
    if (_sameDocument(current, source)) {
      await navigate(destination).timeout(commandTimeout);
    } else if (!activated) {
      return initial;
    }
  }

  // The timetable can render asynchronously even if no navigation was needed.
  // Retry reads only; never activate a control or follow a second link.
  final wait = Stopwatch()..start();
  final timeout = destination != null || activated
      ? const Duration(seconds: 5)
      : const Duration(seconds: 2);
  while (!isDisposed() && wait.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (isDisposed()) return initial;
    if (wait.elapsed >= timeout) break;
    try {
      final url = await readLocation().timeout(timeout - wait.elapsed);
      if (isDisposed()) return initial;
      if (wait.elapsed >= timeout) break;
      if (url == null || url == 'about:blank') continue;
      final location = validateSchoolUrl(url);
      if (location.origin != source.origin) return initial;
      final result = await evaluate(
        extractOnSource,
      ).timeout(timeout - wait.elapsed);
      if (!isDisposed() && _containsTimetable(result)) return result;
    } on TimeoutException {
      break;
    } on FormatException {
      return initial;
    } on PlatformException {
      // The old document can disappear between the URL check and script call.
      continue;
    }
  }
  if (isDisposed()) return initial;
  throw const FormatException('暂未读到可识别的课表。请确认网页已显示课表，如有「列表」视图，也可以切换后重试。');
}

bool _sameDocument(String? url, Uri source) =>
    Uri.tryParse(url ?? '')?.removeFragment() == source.removeFragment();

bool _containsTimetable(Object? result) {
  try {
    decodeSchoolExtraction(result);
    return true;
  } on FormatException {
    return false;
  }
}

Map<Object?, Object?>? _decodeNavigation(Object? result) {
  Object? decoded = result;
  for (var i = 0; i < 3 && decoded is String; i++) {
    try {
      decoded = jsonDecode(decoded);
    } on FormatException {
      return null;
    }
  }
  return decoded is Map ? decoded : null;
}

Uri? _visibleTimetableDestination(Map<Object?, Object?>? match, Uri source) {
  final url = match?['url'];
  if (url is! String) return null;
  try {
    final target = validateSchoolUrl(url);
    return target.origin == source.origin && target != source ? target : null;
  } on FormatException {
    return null;
  }
}

String _navigationScript(Uri source, {bool openDisclosure = false}) =>
    '$_schoolNavigationScript($openDisclosure, ${jsonEncode(source.toString())})';

/// Adds the same-origin timetable click handler to a school document.
String agentSchoolManualNavigationScript(Uri school) =>
    '$_schoolNavigationScript(false, ${jsonEncode(school.origin)}, true)';

/// Finds one exact visible timetable action on the starting HTTPS page.
/// The only scripted clicks are an explicitly marked information dropdown
/// and a unique timetable navigation action without a declared URL.
const _schoolNavigationScript = r'''
((openDisclosure, expectedPage, installManual = false) => {
  let expected;
  try { expected = new URL(expectedPage); } catch (_) { return JSON.stringify(null); }
  if (location.protocol !== 'https:' || location.origin !== expected.origin ||
      (!installManual && (location.pathname !== expected.pathname || location.search !== expected.search))) {
    return JSON.stringify(null);
  }
  const origin = location.origin;
  const labels = new Set([
    '学生个人课表查询', '学生个人课表', '学生课表查询', '学生课表',
    '个人课表查询', '个人课表', '我的课表', '课表查询', '查看课表',
    '查看个人课表', '学期课表', '本学期课表',
  ]);
  const controls = 'a,button,[role="menuitem"],[role="link"],[role="button"]';
  const credentialFields =
    'input[type="password"],input[autocomplete="current-password"],input[autocomplete="new-password"],input[autocomplete="one-time-code"]';
  // Several school systems replace Array.prototype.some/filter with methods
  // that reverse callback arguments. Do not depend on the page's versions.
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
  const labelOf = element => (element.innerText ?? '').normalize('NFKC').replace(/\s+/g, '');
  const visible = element => {
    const doc = element.ownerDocument;
    const view = doc.defaultView;
    if (!view || element.closest('[hidden],[aria-hidden="true"],[inert]')) return false;
    const rect = element.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0 || rect.left >= view.innerWidth ||
        rect.right <= 0 || rect.top >= view.innerHeight || rect.bottom <= 0) return false;
    for (let ancestor = element; ancestor; ancestor = ancestor.parentElement) {
      const style = view.getComputedStyle(ancestor);
      if (style.visibility !== 'visible' || style.opacity === '0') return false;
    }
    const x = (Math.max(0, rect.left) + Math.min(view.innerWidth, rect.right)) / 2;
    const y = (Math.max(0, rect.top) + Math.min(view.innerHeight, rect.bottom)) / 2;
    const hit = doc.elementFromPoint(x, y);
    return hit === element || (hit != null && element.contains(hit));
  };
  const resolve = (value, doc) => {
    if (typeof value !== 'string' || !value.trim()) return null;
    try {
      const url = new URL(value, doc.baseURI);
      return url.protocol === 'https:' && url.origin === origin &&
        !url.username && !url.password && url.href !== doc.location.href
        ? url.href : null;
    } catch (_) {
      return null;
    }
  };
  const hrefOf = element => element.getAttribute('href')?.trim() ?? '';
  const isInertHref = href =>
    !href || href === '#' || /^javascript:\s*(?:void\s*\(\s*0\s*\))?\s*;?$/i.test(href);
  const usable = element => {
    if (!visible(element) ||
        element.closest('[aria-disabled="true"]') ||
        element.matches('[disabled],[download],[formaction],[formmethod]')) return false;
    if (element.tagName === 'BUTTON' && element.type !== 'button') return false;
    const form = element.form ?? element.closest('form');
    return !form?.querySelector(credentialFields);
  };
  const isDisclosure = element => {
    if (labelOf(element) !== '信息查询' || !usable(element) ||
        element.getAttribute('aria-expanded') === 'true' ||
        element.matches('[data-url],[data-href]') || !isInertHref(hrefOf(element))) return false;
    const popup = element.getAttribute('aria-haspopup');
    return popup === 'true' || popup === 'menu' ||
      element.getAttribute('data-toggle') === 'dropdown' ||
      element.getAttribute('data-bs-toggle') === 'dropdown' ||
      element.classList.contains('dropdown-toggle') ||
      (element.getAttribute('aria-expanded') === 'false' &&
        element.ownerDocument.getElementById(element.getAttribute('aria-controls')) != null);
  };
  const uniqueControl = controls => {
    const actions = filterItems(controls, element =>
      !any(controls, other => other !== element && element.contains(other)));
    return actions.length === 1 ? actions[0] : null;
  };
  const captureTimetablePopup = (doc, matchesClick) => {
    const views = new Set([doc.defaultView]);
    try {
      if (window.top.location.origin === origin) views.add(window.top);
    } catch (_) {}
    const handlers = [];
    const targets = new Set();
    let unsafe = false;
    const restore = () => {
      for (const {view, original, wrapped} of handlers) {
        if (view.open === wrapped) view.open = original;
      }
    };
    for (const view of views) {
      const original = view.open;
      const wrapped = function(value, ...rest) {
        if (!matchesClick()) return original.call(view, value, ...rest);
        const url = resolve(value, doc);
        if (url) targets.add(url);
        else unsafe = true;
        return null;
      };
      try {
        view.open = wrapped;
      } catch (_) {
        restore();
        return null;
      }
      if (view.open !== wrapped) {
        restore();
        return null;
      }
      handlers.push({view, original, wrapped});
    }
    return {restore, destination: () => !unsafe && targets.size === 1 ? [...targets][0] : null};
  };
  const activateTimetable = element => {
    const popup = captureTimetablePopup(element.ownerDocument, () => true);
    if (!popup) return null;
    try {
      element.click();
    } finally {
      popup.restore();
    }
    const url = popup.destination();
    return url == null ? {activatedTimetable: true} : {activatedTimetable: true, url};
  };
  const credentialUI = doc => any([...doc.querySelectorAll(credentialFields)], visible);
  const canClickTimetable = element => element.tagName !== 'A' ||
    element.hasAttribute('href') || element.matches('[role],.dropdown-menu a,[role="menu"] a');
  if (installManual) {
    const marker = Symbol.for('checkd.schoolTimetableManualNavigation');
    if (document[marker]) return;
    document[marker] = true;
    window.addEventListener('click', event => {
      if (!event.isTrusted || event.defaultPrevented || event.button !== 0 ||
          event.ctrlKey || event.altKey || event.metaKey || event.shiftKey || credentialUI(document)) return;
      const action = event.composedPath().find(element =>
        element instanceof Element && element.matches(controls) &&
        labels.has(labelOf(element)) && usable(element));
      if (!action) return;
      const href = hrefOf(action);
      const direct = action.tagName === 'A' && action.target.toLowerCase() === '_blank' &&
        !isInertHref(href) ? resolve(href, document) : null;
      if (!direct && (!isInertHref(href) || !canClickTimetable(action))) return;
      const start = location.href.split('#')[0];
      // Chromium's current event is only set while this exact trusted click
      // dispatches. Other popup calls retain WebView's default handling.
      const popup = captureTimetablePopup(document, () => window.event === event);
      const originalTarget = direct ? action.getAttribute('target') : null;
      if (originalTarget != null) action.setAttribute('target', '_self');
      setTimeout(() => {
        popup?.restore();
        if (originalTarget != null && action.getAttribute('target') === '_self') {
          action.setAttribute('target', originalTarget);
        }
        const url = popup?.destination();
        if (url && (!direct || event.defaultPrevented) && location.href.split('#')[0] === start) {
          location.assign(url);
        }
      }, 0);
    }, true);
    return;
  }
  const targets = new Set();
  const actions = [];
  let menu = null;
  const documents = [{doc: document, depth: 0}];
  for (let index = 0; index < documents.length; index++) {
    const {doc, depth} = documents[index];
    if (credentialUI(doc)) continue;
    const items = [...doc.querySelectorAll(controls)].slice(0, 400);
    if (openDisclosure && doc === document) menu = uniqueControl(filterItems(items, isDisclosure));
    for (const element of items) {
      if (!labels.has(labelOf(element)) || !usable(element)) continue;
      const href = hrefOf(element);
      const placeholders = isInertHref(href);
      const values = placeholders
        ? filterItems([element.getAttribute('data-url')?.trim(), element.getAttribute('data-href')?.trim()], Boolean)
        : [href];
      for (const value of values) {
        const url = resolve(value, doc);
        if (url) targets.add(url);
      }
      if (targets.size > 1) return JSON.stringify(null);
      if (placeholders && !values.length && canClickTimetable(element)) actions.push(element);
    }
    if (depth >= 2) continue;
    for (const frame of [...doc.querySelectorAll('iframe,frame')].slice(0, 8)) {
      if (documents.length >= 8) break;
      if (!visible(frame)) continue;
      try {
        const child = frame.contentDocument;
        if (child?.location.origin === origin) documents.push({doc: child, depth: depth + 1});
      } catch (_) {
        // Cross-origin frames are intentionally outside the current page.
      }
    }
  }
  if (targets.size === 1) return JSON.stringify({url: [...targets][0]});
  if (actions.length) {
    const action = uniqueControl(actions);
    return JSON.stringify(action == null ? null : activateTimetable(action));
  }
  if (menu != null) {
    menu.click();
    return JSON.stringify({openedDisclosure: true});
  }
  return JSON.stringify(null);
})
''';
