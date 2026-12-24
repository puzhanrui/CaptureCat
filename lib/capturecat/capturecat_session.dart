/*
 * 抓包猫：只记域名的基线/广告轮次会话。
 * 基于 ProxyPin (Apache-2.0) 改装，见仓库 LICENSE 与 README 的上游署名。
 *
 * 隐私约定：这里只聚合 host + 次数 + 首次/末次时间 + 打点时间，
 * 绝不保存或上传路径、参数、请求头、Cookie、正文。
 * 上传令牌只存手机本地（SharedPreferences），不进代码/仓库。
 */
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CaptureCatHostStat {
  int count = 0;
  int first = 0;
  int last = 0;
}

class CaptureCatSession {
  CaptureCatSession._();
  static final CaptureCatSession instance = CaptureCatSession._();

  static const String appVersion = '1.0.0';
  static const String defaultServer = 'https://logs.susu888.us.ci/capture';

  static const _kServer = 'capturecat_server';
  static const _kToken = 'capturecat_token';
  static const _kPending = 'capturecat_pending_payload';

  /// 界面刷新信号（记录域名/状态变化时 +1）
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  bool recording = false;
  String? label; // baseline | ad
  int startedAt = 0;
  final List<int> marks = <int>[];
  final Map<String, CaptureCatHostStat> hosts = <String, CaptureCatHostStat>{};

  String server = defaultServer;
  String token = '';

  /// 上传失败保留的待重试数据（JSON 字符串），成功后清空
  String? pendingPayload;
  String? pendingLabel;

  bool _loaded = false;

  int get hostCount => hosts.length;
  int get totalCount => hosts.values.fold(0, (a, b) => a + b.count);

  void _notify() => revision.value++;

  Future<void> loadSettings() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      server = prefs.getString(_kServer) ?? defaultServer;
      token = prefs.getString(_kToken) ?? '';
      pendingPayload = prefs.getString(_kPending);
      if (pendingPayload != null) {
        try {
          pendingLabel = (jsonDecode(pendingPayload!) as Map)['label'] as String?;
        } catch (_) {
          pendingPayload = null;
        }
      }
    } catch (_) {
      // 本地存储不可用时用默认值，不阻断抓包
    }
    _notify();
  }

  Future<void> saveSettings(String newServer, String newToken) async {
    server = newServer.trim();
    token = newToken.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kServer, server);
    await prefs.setString(_kToken, token);
    _notify();
  }

  /// 开始一轮：清掉上一轮记录，只统计本轮
  void start(String newLabel) {
    label = newLabel;
    startedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    marks.clear();
    hosts.clear();
    recording = true;
    _notify();
  }

  void mark() {
    if (!recording) return;
    marks.add(DateTime.now().millisecondsSinceEpoch ~/ 1000);
    _notify();
  }

  /// 代理转发入口调用：只传 host，绝不传路径等信息
  void recordHost(String? rawHost) {
    if (!recording || rawHost == null) return;
    var host = rawHost.trim().toLowerCase();
    if (host.isEmpty) return;
    // 去掉端口（IPv6 带方括号时保留括号内地址）
    if (host.startsWith('[')) {
      final end = host.indexOf(']');
      if (end > 0) host = host.substring(1, end);
    } else if (host.contains(':')) {
      host = host.split(':').first;
    }
    if (host.isEmpty || host == 'localhost' || host == '127.0.0.1' || host == '::1') return;
    // 上传服务器自身不算番茄流量
    final serverHost = Uri.tryParse(server)?.host.toLowerCase();
    if (serverHost != null && serverHost.isNotEmpty && host == serverHost) return;

    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final stat = hosts.putIfAbsent(host, () => CaptureCatHostStat());
    if (stat.count == 0) stat.first = now;
    stat.count++;
    stat.last = now;
    _notify();
  }

  /// 停止并生成上传数据（同时落盘保留，上传失败可重试）
  Future<String> stopAndBuildPayload() async {
    recording = false;
    final endedAt = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final hostList = hosts.entries
        .map((e) => <String, dynamic>{
              'host': e.key,
              'count': e.value.count,
              'first': e.value.first,
              'last': e.value.last,
            })
        .toList()
      ..sort((a, b) => (a['host'] as String).compareTo(b['host'] as String));
    final payload = <String, dynamic>{
      'label': label ?? 'baseline',
      'started_at': startedAt,
      'ended_at': endedAt,
      'marks': List<int>.from(marks),
      'hosts': hostList,
      'app_version': appVersion,
    };
    pendingPayload = jsonEncode(payload);
    pendingLabel = payload['label'] as String;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPending, pendingPayload!);
    } catch (_) {}
    _notify();
    return pendingPayload!;
  }

  Future<void> _clearPending() async {
    pendingPayload = null;
    pendingLabel = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPending);
    } catch (_) {}
    _notify();
  }

  /// 上传待重试数据。返回 null 表示成功，否则是中文错误提示（数据保留）。
  Future<String?> uploadPending() async {
    final payload = pendingPayload;
    if (payload == null) return '没有待上传的数据';
    if (server.trim().isEmpty) return '还没填服务器地址，数据已保留，填好后点「重试上传」';
    if (token.trim().isEmpty) return '还没填上传令牌，数据已保留，填好后点「重试上传」';

    var base = server.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    final uri = Uri.tryParse('$base/api/sessions');
    if (uri == null || !uri.hasScheme) return '服务器地址不对，数据已保留，请检查后重试';

    final client = HttpClient();
    // 直连上传，不走本机代理，避免绕回自己的抓包口
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 15);
    try {
      final request = await client.postUrl(uri).timeout(const Duration(seconds: 20));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer ${token.trim()}');
      request.headers.set(HttpHeaders.contentTypeHeader, 'application/json; charset=utf-8');
      request.write(payload);
      final response = await request.close().timeout(const Duration(seconds: 20));
      final body = await response.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
      if (response.statusCode >= 200 && response.statusCode < 300) {
        await _clearPending();
        return null;
      }
      final brief = body.length > 120 ? body.substring(0, 120) : body;
      return '上传失败（服务器返回 ${response.statusCode}）$brief，数据已保留，可点「重试上传」';
    } on TimeoutException {
      return '上传超时，数据已保留，检查网络后点「重试上传」';
    } catch (e) {
      return '上传失败：$e，数据已保留，可点「重试上传」';
    } finally {
      client.close(force: true);
    }
  }
}
