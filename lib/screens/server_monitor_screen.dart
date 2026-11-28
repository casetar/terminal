import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:dartssh2/dartssh2.dart';

import '../theme/app_theme.dart';

class ServerMonitorScreen extends StatefulWidget {
  final SSHClient client;
  final String hostLabel;

  const ServerMonitorScreen({
    super.key,
    required this.client,
    required this.hostLabel,
  });

  @override
  State<ServerMonitorScreen> createState() => _ServerMonitorScreenState();
}

class _ServerMonitorScreenState extends State<ServerMonitorScreen> {
  bool _loading = true;
  String? _error;
  DateTime? _updatedAt;
  String _os = '—';
  String _uptime = '—';
  String _load = '—';
  double? _memoryUsed;
  double? _memoryTotal;
  double? _diskUsed;
  double? _diskTotal;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      const command = "printf '%s\\n' SAVUN_MONITOR; uname -s 2>/dev/null; cat /proc/loadavg 2>/dev/null; grep -E '^(MemTotal|MemAvailable):' /proc/meminfo 2>/dev/null; df -Pk / 2>/dev/null | tail -n 1; uptime 2>/dev/null";
      final result = await widget.client.runWithResult(
        command,
        stdout: true,
        stderr: true,
      ).timeout(const Duration(seconds: 12));
      final output = utf8.decode(result.stdout, allowMalformed: true);
      final lines = output.split(RegExp(r'\r?\n')).where((line) => line.trim().isNotEmpty).toList();
      final loadLine = lines.firstWhere(
        (line) => RegExp(r'^\d+(?:\.\d+)?\s+\d').hasMatch(line),
        orElse: () => '',
      );
      final memTotalLine = lines.firstWhere((line) => line.startsWith('MemTotal:'), orElse: () => '');
      final memAvailableLine = lines.firstWhere((line) => line.startsWith('MemAvailable:'), orElse: () => '');
      final diskLine = lines.firstWhere((line) => line.contains('%') && line.split(RegExp(r'\s+')).length >= 5, orElse: () => '');
      final uptimeLine = lines.firstWhere((line) => line.toLowerCase().contains('up '), orElse: () => '');

      double? memoryValue(String line) {
        final match = RegExp(r':\s*(\d+)').firstMatch(line);
        return match == null ? null : double.tryParse(match.group(1)!)! * 1024;
      }

      final total = memoryValue(memTotalLine);
      final available = memoryValue(memAvailableLine);
      final diskParts = diskLine.trim().split(RegExp(r'\s+'));
      final diskTotal = diskParts.length >= 5 ? double.tryParse(diskParts[1]) : null;
      final diskUsed = diskParts.length >= 5 ? double.tryParse(diskParts[2]) : null;

      if (!mounted) return;
      setState(() {
        _os = lines.length > 1 ? lines[1] : '—';
        _load = loadLine.isEmpty ? 'Unavailable' : loadLine.split(RegExp(r'\s+')).take(3).join(' / ');
        _memoryTotal = total;
        _memoryUsed = total != null && available != null ? total - available : null;
        _diskTotal = diskTotal == null ? null : diskTotal * 1024;
        _diskUsed = diskUsed == null ? null : diskUsed * 1024;
        _uptime = uptimeLine.isEmpty ? 'Unavailable' : uptimeLine.replaceFirst(RegExp(r'^.*?up\s+'), '');
        _updatedAt = DateTime.now();
        _loading = false;
      });
      if (result.exitCode != 0 && output.trim().isEmpty) {
        throw StateError(utf8.decode(result.stderr, allowMalformed: true));
      }
    } catch (e) {
      if (mounted) setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  String _bytes(double? value) {
    if (value == null) return 'Unavailable';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var amount = value;
    var index = 0;
    while (amount >= 1024 && index < units.length - 1) {
      amount /= 1024;
      index++;
    }
    return '${amount.toStringAsFixed(1)} ${units[index]}';
  }

  Widget _metric(String title, String value, {double? progress}) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12)),
            const SizedBox(height: 8),
            Text(value, style: const TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.w600)),
            if (progress != null) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(value: progress.clamp(0, 1), minHeight: 6),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final memoryRatio = _memoryTotal != null && _memoryTotal! > 0 && _memoryUsed != null
        ? _memoryUsed! / _memoryTotal!
        : null;
    final diskRatio = _diskTotal != null && _diskTotal! > 0 && _diskUsed != null
        ? _diskUsed! / _diskTotal!
        : null;
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Text('Server status · ${widget.hostLabel}', style: const TextStyle(fontSize: 15)),
        actions: [
          IconButton(
            onPressed: _loading ? null : _refresh,
            icon: const Icon(Icons.refresh, color: AppTheme.accent),
            tooltip: 'Refresh metrics',
          ),
        ],
      ),
      body: _loading && _updatedAt == null
          ? const Center(child: CircularProgressIndicator(color: AppTheme.accent))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(_error!, style: const TextStyle(color: AppTheme.danger)),
                    ),
                  ),
                Text('SYSTEM', style: TextStyle(color: AppTheme.accent, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                const SizedBox(height: 8),
                _metric('Operating system', _os),
                _metric('Uptime', _uptime),
                _metric('Load average · 1 / 5 / 15 min', _load),
                const SizedBox(height: 12),
                Text('RESOURCES', style: TextStyle(color: AppTheme.accent, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                const SizedBox(height: 8),
                _metric('Memory', _memoryUsed == null ? 'Unavailable' : '${_bytes(_memoryUsed)} / ${_bytes(_memoryTotal)}', progress: memoryRatio),
                _metric('Root filesystem', _diskUsed == null ? 'Unavailable' : '${_bytes(_diskUsed)} / ${_bytes(_diskTotal)}', progress: diskRatio),
                if (_updatedAt != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text('Updated ${TimeOfDay.fromDateTime(_updatedAt!).format(context)}', style: const TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
                  ),
                if (_loading) const LinearProgressIndicator(minHeight: 2),
              ],
            ),
    );
  }
}
