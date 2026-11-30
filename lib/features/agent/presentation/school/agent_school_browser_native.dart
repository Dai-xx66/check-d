import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:webview_flutter/webview_flutter.dart' as mobile;
import 'package:webview_windows/webview_windows.dart' as windows;

import 'agent_school_browser_contract.dart';
import 'agent_school_browser_fallback.dart';
import 'agent_school_navigation.dart';

const _capabilityNote = '请先在网页自行登录，再点「一键提取课表」。若无法自动进入课表页，请手动打开后重试，也可粘贴课表或添加截图。';

AgentSchoolBrowser createSchoolBrowser() => switch (defaultTargetPlatform) {
  TargetPlatform.windows => _WindowsSchoolBrowser(),
  TargetPlatform.android || TargetPlatform.iOS => _MobileSchoolBrowser(),
  _ => FallbackSchoolBrowser(),
};

class _MobileSchoolBrowser implements AgentSchoolBrowser {
  mobile.WebViewController? _controller;
  bool _disposed = false;
  @override
  bool get canExtract => true;
  @override
  String get capabilityNote => _capabilityNote;
  @override
  Future<void> open(Uri url) async {
    validateSchoolUrl(url.toString());
    if (_disposed) return;
    final controller = _controller ??= mobile.WebViewController();
    await controller.setJavaScriptMode(mobile.JavaScriptMode.unrestricted);
    await controller.setNavigationDelegate(
      mobile.NavigationDelegate(
        onNavigationRequest: (request) {
          if (!request.isMainFrame) return mobile.NavigationDecision.navigate;
          try {
            validateSchoolUrl(request.url);
            return mobile.NavigationDecision.navigate;
          } catch (_) {
            return mobile.NavigationDecision.prevent;
          }
        },
      ),
    );
    if (!_disposed) await controller.loadRequest(url);
  }

  @override
  Widget buildView() => _controller == null
      ? const SizedBox.shrink()
      : mobile.WebViewWidget(controller: _controller!);
  @override
  Future<Object?> extract({int? academicYear, int? semester}) async {
    final controller = _controller;
    if (controller == null || _disposed) {
      throw const FormatException('请先打开课表网页。');
    }
    if (academicYear != null && semester != null) {
      await selectSchoolSemester(
        evaluate: controller.runJavaScriptReturningResult,
        readLocation: controller.currentUrl,
        academicYear: academicYear,
        semester: semester,
      );
    }
    return readSchoolTimetable(
      evaluate: controller.runJavaScriptReturningResult,
      readLocation: controller.currentUrl,
      navigate: controller.loadRequest,
      isDisposed: () => _disposed,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    final controller = _controller;
    if (controller != null) {
      unawaited(controller.loadHtmlString('').catchError((_) {}));
    }
  }
}

class _WindowsSchoolBrowser implements AgentSchoolBrowser {
  windows.WebviewController? _controller;
  StreamSubscription<String>? _navigation;
  String? _manualNavigationScriptId;
  bool _disposed = false;
  String? _currentUrl;
  @override
  bool get canExtract => true;
  @override
  String get capabilityNote => _capabilityNote;
  @override
  Future<void> open(Uri url) async {
    validateSchoolUrl(url.toString());
    if (_disposed) return;
    if (_controller == null) {
      if (await windows.WebviewController.getWebViewVersion() == null) {
        throw const FormatException(
          '未检测到WebView2运行库。请在浏览器打开教务网站，复制课表到下方或导出文件。',
        );
      }
      if (_disposed) return;
      final controller = windows.WebviewController();
      _controller = controller;
      await controller.initialize();
      if (_disposed) return;
      await controller.setPopupWindowPolicy(
        windows.WebviewPopupWindowPolicy.deny,
      );
      _navigation = controller.url.listen((value) {
        _currentUrl = value;
        if (value == 'about:blank') return;
        try {
          validateSchoolUrl(value);
        } catch (_) {
          // This plugin exposes URL-change events rather than a pre-navigation
          // delegate. Stop unsafe redirects; extraction also rechecks location.
          unawaited(
            controller
                .stop()
                .then((_) => controller.loadUrl('about:blank'))
                .catchError((_) {}),
          );
        }
      });
    }
    if (_disposed) return;
    final controller = _controller!;
    if (_manualNavigationScriptId case final scriptId?) {
      await controller.removeScriptToExecuteOnDocumentCreated(scriptId);
      _manualNavigationScriptId = null;
    }
    if (_disposed) return;
    _manualNavigationScriptId = await controller
        .addScriptToExecuteOnDocumentCreated(
          agentSchoolManualNavigationScript(url),
        );
    if (_disposed) return;
    _currentUrl = url.toString();
    await controller.loadUrl(url.toString());
  }

  @override
  Widget buildView() => _controller?.value.isInitialized != true
      ? const SizedBox.shrink()
      : windows.Webview(
          _controller!,
          permissionRequested: (_, _, _) =>
              windows.WebviewPermissionDecision.deny,
        );
  @override
  Future<Object?> extract({int? academicYear, int? semester}) async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _disposed) {
      throw const FormatException('请先打开课表网页。');
    }
    if (academicYear != null && semester != null) {
      await selectSchoolSemester(
        evaluate: controller.executeScript,
        readLocation: () async => _currentUrl,
        academicYear: academicYear,
        semester: semester,
      );
    }
    return readSchoolTimetable(
      evaluate: controller.executeScript,
      readLocation: () async => _currentUrl,
      navigate: (url) => controller.loadUrl(url.toString()),
      isDisposed: () => _disposed,
    );
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_navigation?.cancel());
    final controller = _controller;
    if (controller != null) unawaited(controller.dispose().catchError((_) {}));
  }
}
