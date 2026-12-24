/*
 * 抓包猫「抓广告模式」中文界面（深色适配，414pt 宽度）。
 * 基于 ProxyPin (Apache-2.0) 改装，见仓库 LICENSE 与 README 的上游署名。
 */
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:proxypin/capturecat/capturecat_session.dart';
import 'package:proxypin/native/vpn.dart';
import 'package:proxypin/network/bin/server.dart';
import 'package:proxypin/ui/launch/launch.dart';
import 'package:proxypin/utils/lang.dart';

class CaptureCatPage extends StatefulWidget {
  final ProxyServer proxyServer;
  const CaptureCatPage({super.key, required this.proxyServer});

  @override
  State<CaptureCatPage> createState() => _CaptureCatPageState();
}

class _CaptureCatPageState extends State<CaptureCatPage> {
  final session = CaptureCatSession.instance;
  final _serverController = TextEditingController();
  final _tokenController = TextEditingController();
  bool _busy = false;
  bool _vpnOn = false;
  String _status = '还没开始。先填好下面的服务器和令牌，再选一轮开始。';
  Timer? _vpnTimer;

  @override
  void initState() {
    super.initState();
    session.loadSettings().then((_) {
      if (!mounted) return;
      _serverController.text = session.server;
      _tokenController.text = session.token;
      if (session.pendingPayload != null) {
        setState(() => _status = '有一轮数据还没上传成功，已保留在手机里，点「重试上传」。');
      }
    });
    _refreshVpn();
    _vpnTimer = Timer.periodic(const Duration(seconds: 2), (_) => _refreshVpn());
  }

  @override
  void dispose() {
    _vpnTimer?.cancel();
    _serverController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _refreshVpn() async {
    try {
      final on = await Vpn.isRunning();
      if (mounted && on != _vpnOn) setState(() => _vpnOn = on);
    } catch (_) {}
  }

  String get _labelText => session.label == 'ad' ? '广告轮' : '基线轮';

  Future<void> _saveSettings() async {
    await session.saveSettings(_serverController.text, _tokenController.text);
    if (mounted) setState(() => _status = '服务器和令牌已存到手机本地。');
  }

  Future<void> _startRound(String label) async {
    if (_busy || session.recording) return;
    setState(() => _busy = true);
    try {
      await _saveSettingsSilent();
      // 只记域名：关掉 HTTPS 解密，不用装证书，也不碰正文
      widget.proxyServer.enableSsl = false;
      await widget.proxyServer.configuration.flushConfig();
      if (Platform.isIOS) {
        await widget.proxyServer.retryBind();
      }
      final wasOn = await Vpn.isRunning().catchError((_) => false);
      if (!wasOn) {
        Vpn.startVpn('127.0.0.1', widget.proxyServer.port, widget.proxyServer.configuration);
        SocketLaunch.startStatus.value = ValueWrap.of(true);
      }
      session.start(label);
      if (mounted) {
        setState(() {
          _status = label == 'ad'
              ? '广告轮记录中。切到番茄小说，广告一出现就切回来点「广告出现了」。'
              : '基线轮记录中。切到番茄小说正常看一会儿（不要触发广告），回来点「停止并上传」。';
          if (!wasOn) _status += '\n如果系统弹出 VPN 配置提示，点「允许」。';
        });
      }
      _refreshVpn();
    } catch (e) {
      if (mounted) setState(() => _status = '开始失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveSettingsSilent() async {
    await session.saveSettings(_serverController.text, _tokenController.text);
  }

  void _mark() {
    session.mark();
    setState(() => _status = '已打点（第 ${session.marks.length} 次），继续看广告或回来停止上传。');
  }

  Future<void> _stopAndUpload() async {
    if (_busy || !session.recording) return;
    setState(() {
      _busy = true;
      _status = '正在停止并上传…';
    });
    try {
      final hostCount = session.hostCount;
      await session.stopAndBuildPayload();
      // 先停 VPN 再上传，避免上传绕回自己的抓包口，也恢复手机网络
      Vpn.stopVpn();
      SocketLaunch.startStatus.value = ValueWrap.of(false);
      final error = await session.uploadPending();
      if (!mounted) return;
      setState(() {
        _status = error ?? '$_labelText上传成功（$hostCount 个域名）。可以开始下一轮了。';
      });
      _refreshVpn();
    } catch (e) {
      if (mounted) setState(() => _status = '停止/上传失败：$e，数据已保留，可点「重试上传」。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _retryUpload() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = '正在重试上传…';
    });
    try {
      await _saveSettingsSilent();
      final error = await session.uploadPending();
      if (mounted) setState(() => _status = error ?? '重试上传成功。');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('抓包猫', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
        centerTitle: true,
      ),
      body: ValueListenableBuilder<int>(
        valueListenable: session.revision,
        builder: (context, _, __) {
          final recording = session.recording;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        recording ? '正在记录：$_labelText' : '当前没有在记录',
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 6),
                      Text('已记域名：${session.hostCount} 个（共 ${session.totalCount} 次连接）'),
                      Text('打点：${session.marks.length} 次'),
                      Text('VPN：${_vpnOn ? '已开启' : '未开启'}'),
                      if (session.pendingPayload != null)
                        Text(
                          '待上传：${session.pendingLabel == 'ad' ? '广告轮' : '基线轮'}数据还没传上去',
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      const SizedBox(height: 8),
                      Text(_status, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: FilledButton(
                      onPressed: recording || _busy ? null : () => _startRound('baseline'),
                      style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: const Text('开始基线轮'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: recording || _busy ? null : () => _startRound('ad'),
                      style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: const Text('开始广告轮'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              FilledButton.tonal(
                onPressed: recording && !_busy ? _mark : null,
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                child: const Text('广告出现了（打点）'),
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: recording && !_busy ? _stopAndUpload : null,
                style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                child: Text(_busy ? '处理中…' : '停止并上传'),
              ),
              if (session.pendingPayload != null && !recording) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed: _busy ? null : _retryUpload,
                  style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 14)),
                  child: const Text('重试上传'),
                ),
              ],
              const SizedBox(height: 20),
              Text('设置', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 8),
              TextField(
                controller: _serverController,
                keyboardType: TextInputType.url,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '服务器地址',
                  hintText: 'https://logs.susu888.us.ci/capture',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _tokenController,
                obscureText: true,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '上传令牌',
                  hintText: '只存手机本地，不会上传到代码仓库',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _busy ? null : _saveSettings,
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 12)),
                child: const Text('保存设置'),
              ),
              const SizedBox(height: 16),
              Text(
                '说明：只记域名、次数和时间，不记路径、参数、请求头、Cookie 和正文，也不用装证书。\n'
                '基线轮：正常看小说不触发广告；广告轮：触发广告，出现时打点。两轮差集就是广告域名。',
                style: theme.textTheme.bodySmall,
              ),
            ],
          );
        },
      ),
    );
  }
}
