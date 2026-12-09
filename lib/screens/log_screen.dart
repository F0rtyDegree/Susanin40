import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/log_service.dart';

/// Экран просмотра и очистки журнала работы (§4.12, §8 T15).
class LogScreen extends StatefulWidget {
  final LogService logService;

  const LogScreen({super.key, required this.logService});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  List<File> _files = const <File>[];
  File? _selectedFile;
  String _content = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final files = await widget.logService.listLogFiles();
    File? target = _selectedFile;
    if (target == null || !files.any((f) => f.path == target!.path)) {
      target = files.isNotEmpty ? files.first : null;
    }

    String text = '';
    if (target != null && await target.exists()) {
      final raw = await target.readAsString();
      // Ограничиваем вывод последними 300 строками для быстрого рендера
      final lines = raw.split('\n');
      final tail = lines.length > 300 ? lines.sublist(lines.length - 300) : lines;
      text = tail.join('\n');
    } else if (widget.logService.recentLines.isNotEmpty) {
      text = widget.logService.recentLines.join('\n');
    } else {
      text = 'Журнал пуст';
    }

    if (!mounted) return;
    setState(() {
      _files = files;
      _selectedFile = target;
      _content = text;
      _loading = false;
    });
  }

  Future<void> _copyToClipboard() async {
    await Clipboard.setData(ClipboardData(text: _content));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Журнал скопирован в буфер обмена')),
    );
  }

  Future<void> _clearLogs() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Очистить журнал?'),
        content: const Text('Все файлы логов будут удалены безвозвратно.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Очистить'),
          ),
        ],
      ),
    );
    if (ok != true) return;

    await widget.logService.clearAll();
    await _reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Журнал'),
        actions: [
          IconButton(
            icon: const Icon(Icons.copy),
            tooltip: 'Копировать',
            onPressed: _content.isEmpty ? null : _copyToClipboard,
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Очистить',
            onPressed: _clearLogs,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_files.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                    child: DropdownButton<String>(
                      value: _selectedFile?.path,
                      isExpanded: true,
                      items: _files.map((f) {
                        final name = f.path.split('/').last;
                        return DropdownMenuItem<String>(
                          value: f.path,
                          child: Text(name),
                        );
                      }).toList(),
                      onChanged: (path) async {
                        if (path == null) return;
                        _selectedFile = File(path);
                        await _reload();
                      },
                    ),
                  ),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: SelectableText(
                      _content,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
