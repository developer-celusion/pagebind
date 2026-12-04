import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:pagebind/pagebind.dart';

void main() {
  runApp(const PageBindExampleApp());
}

class PageBindExampleApp extends StatelessWidget {
  const PageBindExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PageBind Example',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: const CaptureToPdfPage(),
    );
  }
}

class CaptureToPdfPage extends StatefulWidget {
  const CaptureToPdfPage({super.key});

  @override
  State<CaptureToPdfPage> createState() => _CaptureToPdfPageState();
}

class _CaptureToPdfPageState extends State<CaptureToPdfPage> {
  PageBindSession? _session;
  Compression _compression = const Compression.balanced();
  PdfTask? _activeTask;
  PdfProgress? _progress;
  PdfResult? _lastPdf;
  String? _statusMessage;

  @override
  void initState() {
    super.initState();
    unawaited(_initSession());
  }

  Future<void> _initSession() async {
    final hasLost = await PageBind.hasLostData();
    final session = await PageBind.createSession(
      config: PageBindConfig(compression: _compression),
    );
    if (hasLost) {
      final recovered = await session.recoverLostData();
      if (recovered.isNotEmpty && mounted) {
        setState(() {
          _statusMessage = 'Recovered ${recovered.length} photo after restart.';
        });
      }
    }
    if (!mounted) {
      await session.dispose();
      return;
    }
    setState(() {
      _session = session;
    });
  }

  @override
  void dispose() {
    final session = _session;
    if (session != null) {
      unawaited(session.dispose());
    }
    super.dispose();
  }

  Future<void> _runSafely(
    Future<void> Function(PageBindSession s) action,
  ) async {
    final session = _session;
    if (session == null) return;
    try {
      await action(session);
    } on PageBindException catch (e) {
      if (!mounted) return;
      setState(() {
        _statusMessage = '${e.code.name}: ${e.message}';
      });
    }
  }

  Future<void> _createPdf() async {
    final session = _session;
    if (session == null) return;

    try {
      final task = session.createPdf(
        options: const PdfOptions(
          pageSize: PageSize.a4,
          orientation: PageOrientation.portrait,
          margin: 24,
          fit: PageFit.contain,
          fileName: 'scan_bundle.pdf',
        ),
      );
      setState(() {
        _activeTask = task;
        _progress = const PdfProgress(done: 0, total: 1);
        _lastPdf = null;
        _statusMessage = null;
      });

      final sub = task.progress.listen((p) {
        if (mounted) {
          setState(() => _progress = p);
        }
      });

      final result = await task.result;
      await sub.cancel();
      if (!mounted) return;
      setState(() {
        _activeTask = null;
        _progress = null;
        _lastPdf = result;
        _statusMessage =
            'Created ${result.pageCount}-page PDF (${(result.sizeBytes / 1024).toStringAsFixed(1)} KB).';
      });
    } on PageBindException catch (e) {
      if (!mounted) return;
      setState(() {
        _activeTask = null;
        _progress = null;
        _statusMessage = '${e.code.name}: ${e.message}';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    return Scaffold(
      appBar: AppBar(
        title: const Text('pagebind Example'),
        actions: [
          if (session != null && session.items.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep),
              tooltip: 'Clear all',
              onPressed: () => _runSafely((s) => s.clear()),
            ),
        ],
      ),
      body: session == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: () => _runSafely(
                          (s) => s.captureFromCamera(compression: _compression),
                        ),
                        icon: const Icon(Icons.camera_alt),
                        label: const Text('Camera'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _runSafely((s) async {
                          final res = await s.pickImages(
                            limit: 10,
                            compression: _compression,
                          );
                          if (res.rejected.isNotEmpty && mounted) {
                            setState(() {
                              _statusMessage =
                                  '${res.rejected.length} item(s) rejected.';
                            });
                          }
                        }),
                        icon: const Icon(Icons.photo_library),
                        label: const Text('Photos'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: () => _runSafely(
                          (s) => s.pickFiles(compression: _compression),
                        ),
                        icon: const Icon(Icons.folder_open),
                        label: const Text('Files'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: SegmentedButton<CompressionPreset>(
                    segments: const [
                      ButtonSegment(
                        value: CompressionPreset.small,
                        label: Text('Small'),
                      ),
                      ButtonSegment(
                        value: CompressionPreset.balanced,
                        label: Text('Balanced'),
                      ),
                      ButtonSegment(
                        value: CompressionPreset.high,
                        label: Text('High'),
                      ),
                      ButtonSegment(
                        value: CompressionPreset.original,
                        label: Text('Original'),
                      ),
                    ],
                    selected: {_compression.preset},
                    onSelectionChanged: (selected) {
                      final preset = selected.first;
                      setState(() {
                        _compression = switch (preset) {
                          CompressionPreset.small => const Compression.small(),
                          CompressionPreset.balanced =>
                            const Compression.balanced(),
                          CompressionPreset.high => const Compression.high(),
                          CompressionPreset.original =>
                            const Compression.original(),
                          CompressionPreset.custom =>
                            const Compression.balanced(),
                        };
                      });
                    },
                  ),
                ),
                if (_statusMessage != null)
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(
                      _statusMessage!,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                if (_activeTask != null && _progress != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        Expanded(
                          child: LinearProgressIndicator(
                            value: _progress!.total > 0
                                ? _progress!.done / _progress!.total
                                : null,
                          ),
                        ),
                        TextButton(
                          onPressed: () => _activeTask?.cancel(),
                          child: const Text('Cancel'),
                        ),
                      ],
                    ),
                  ),
                Expanded(
                  child: StreamBuilder<List<PageItem>>(
                    stream: session.changes,
                    initialData: session.items,
                    builder: (context, snapshot) {
                      final items = snapshot.data ?? const <PageItem>[];
                      if (items.isEmpty) {
                        return const Center(
                          child: Text(
                            'Add pages using Camera, Photos, or Files.',
                          ),
                        );
                      }
                      return ReorderableListView.builder(
                        itemCount: items.length,
                        onReorder: (oldIndex, newIndex) {
                          final target = newIndex > oldIndex
                              ? newIndex - 1
                              : newIndex;
                          session.move(from: oldIndex, to: target);
                        },
                        itemBuilder: (context, index) {
                          final item = items[index];
                          return ListTile(
                            key: ValueKey(item.id),
                            leading: RotatedBox(
                              quarterTurns: item.rotation,
                              child: Image.file(
                                File(item.thumbnailPath),
                                width: 48,
                                height: 48,
                                fit: BoxFit.cover,
                              ),
                            ),
                            title: Text(
                              item.displayName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${item.width}x${item.height} • ~${(item.estimatedBytes / 1024).round()} KB',
                            ),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.rotate_right),
                                  onPressed: () => session.rotate(item.id),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.close),
                                  onPressed: () => session.remove(item.id),
                                ),
                              ],
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
                SafeArea(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: FilledButton(
                            onPressed: _activeTask == null ? _createPdf : null,
                            child: const Text('Create PDF'),
                          ),
                        ),
                        if (_lastPdf != null) ...[
                          const SizedBox(width: 8),
                          OutlinedButton.icon(
                            onPressed: () => PageBind.saveAs(_lastPdf!),
                            icon: const Icon(Icons.save_alt),
                            label: const Text('Save As'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
