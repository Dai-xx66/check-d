import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';

import 'agent_school_browser_contract.dart';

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
  final initial = await evaluate(
    agentSchoolExtractionScript,
  ).timeout(commandTimeout);
  if (_containsTimetable(initial) || isDisposed()) return initial;

  var match = _decodeNavigation(
    await evaluate(
      _navigationScript(openDisclosure: true),
    ).timeout(commandTimeout),
  );
  if (match?['openedDisclosure'] == true) {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    if (isDisposed() ||
        Uri.tryParse(await readLocation().timeout(commandTimeout) ?? '') !=
            source) {
      return initial;
    }
    match = _decodeNavigation(
      await evaluate(_navigationScript()).timeout(commandTimeout),
    );
  }
  final destination = _visibleTimetableDestination(match, source);
  if (destination == null || isDisposed()) return initial;
  // Keep the user's navigation if the document changed during inspection.
  final current = await readLocation().timeout(commandTimeout);
  if (isDisposed() || current == null || Uri.tryParse(current) != source) {
    return initial;
  }
  await navigate(destination).timeout(commandTimeout);

  // WebView navigation can finish before an AJAX-rendered table appears.
  // Retry reads only; never follow more links or repeat the navigation.
  final wait = Stopwatch()..start();
  const timeout = Duration(seconds: 5);
  while (!isDisposed() && wait.elapsed < timeout) {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    if (isDisposed() || wait.elapsed >= timeout) return initial;
    final remaining = timeout - wait.elapsed;
    try {
      final url = await readLocation().timeout(remaining);
      if (isDisposed() || wait.elapsed >= timeout) return initial;
      if (url == null || url == 'about:blank') continue;
      final location = validateSchoolUrl(url);
      if (location.origin != source.origin) return initial;
      final result = await evaluate(
        agentSchoolExtractionScript,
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
  throw const FormatException('已打开课表链接，但暂未读取到表格。请确认网页已经显示课表后再提取。');
}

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

String _navigationScript({bool openDisclosure = false}) =>
    '$_schoolNavigationScript($openDisclosure)';

/// Inspects exact visible timetable links on the current HTTPS origin.
/// At most one inert, explicitly marked 信息查询 dropdown may be opened.
const _schoolNavigationScript = r'''
(openDisclosure => {
  if (location.protocol !== 'https:') return JSON.stringify(null);
  const origin = location.origin;
  const labels = new Set([
    '学生个人课表查询', '学生个人课表', '学生课表查询', '学生课表',
    '个人课表查询', '个人课表', '我的课表', '课表查询', '查看课表',
    '查看个人课表', '学期课表', '本学期课表',
  ]);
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
    if (!value) return null;
    try {
      const url = new URL(value, doc.baseURI);
      return url.protocol === 'https:' && url.origin === origin &&
        !url.username && !url.password && url.href !== doc.location.href
        ? url.href : null;
    } catch (_) {
      return null;
    }
  };
  const isInformationDisclosure = element => {
    if (labelOf(element) !== '信息查询' || !visible(element) ||
        element.getAttribute('aria-expanded') === 'true' ||
        element.matches('[onclick],[data-url],[data-href],[formaction],[download],[disabled]')) return false;
    const href = element.getAttribute('href')?.trim() ?? '';
    if (element.tagName === 'A' && href && href !== '#') return false;
    if (element.tagName === 'BUTTON' && element.type !== 'button') return false;
    const popup = element.getAttribute('aria-haspopup');
    return popup === 'true' || popup === 'menu' ||
      element.getAttribute('data-toggle') === 'dropdown' ||
      element.getAttribute('data-bs-toggle') === 'dropdown' ||
      (href === '#' && element.classList.contains('dropdown-toggle')) ||
      (element.getAttribute('aria-expanded') === 'false' &&
        element.ownerDocument.getElementById(element.getAttribute('aria-controls')) != null);
  };
  const targets = new Set();
  let menu = null;
  const documents = [{doc: document, depth: 0}];
  for (let index = 0; index < documents.length; index++) {
    const {doc, depth} = documents[index];
    const loginFields = doc.querySelectorAll('input[type="password"],input[autocomplete="one-time-code"]');
    if ([...loginFields].some(visible)) continue;
    if (openDisclosure && doc === document) {
      const disclosures = [...doc.querySelectorAll('a,button')]
        .slice(0, 400).filter(isInformationDisclosure);
      if (disclosures.length === 1) menu = disclosures[0];
    }
    const anchors = doc.querySelectorAll('a[href],a[data-url],a[data-href]');
    for (const anchor of [...anchors].slice(0, 400)) {
      if (!labels.has(labelOf(anchor)) || !visible(anchor) || anchor.hasAttribute('download')) continue;
      const href = anchor.getAttribute('href')?.trim() ?? '';
      const placeholder = !href || href === '#' || /^javascript:\s*(?:void\s*\(\s*0\s*\))?\s*;?$/i.test(href);
      const values = placeholder
        ? [anchor.getAttribute('data-url')?.trim(), anchor.getAttribute('data-href')?.trim()]
        : [href];
      for (const value of values) {
        const url = resolve(value, doc);
        if (url) targets.add(url);
      }
      if (targets.size > 1) return JSON.stringify(null);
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
  if (menu != null) {
    menu.click();
    return JSON.stringify({openedDisclosure: true});
  }
  return JSON.stringify(null);
})
''';
