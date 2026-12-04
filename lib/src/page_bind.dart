import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'channel.dart';
import 'models.dart';
import 'pdf_writer.dart';

/// Entry point for creating and managing `pagebind` capture-to-PDF sessions.
class PageBind {
  PageBind._();

  static PageBindPlatform _platform = MethodChannelPageBind();

  /// Overrides the platform implementation for testing.
  @visibleForTesting
  static set debugPlatformOverride(PageBindPlatform? platform) {
    _platform = platform ?? MethodChannelPageBind();
  }

  /// Creates a new [PageBindSession] with an isolated app-private cache folder.
  ///
  /// Automatically purges stale sessions older than [config.staleSessionMaxAge]
  /// before creating the new session.
  static Future<PageBindSession> createSession({
    PageBindConfig config = const PageBindConfig(),
  }) async {
    final info = await _platform.createSession(
      maxInputBytesPerFile: config.maxInputBytesPerFile,
      maxPixelDimension: config.maxPixelDimension,
      staleSessionMaxAgeMs: config.staleSessionMaxAge.inMilliseconds,
    );
    return PageBindSession._(
      platform: _platform,
      config: config,
      sessionId: info.sessionId,
      sessionDir: info.sessionDir,
    );
  }

  /// Returns `true` if Android killed the app while the system camera was open
  /// and a captured photo is waiting to be recovered.
  ///
  /// Always returns `false` on iOS.
  static Future<bool> hasLostData() => _platform.hasLostData();

  /// Purges un-disposed session cache directories older than [maxAge].
  ///
  /// Returns the number of purged sessions.
  static Future<int> purgeStaleSessions({
    Duration maxAge = const Duration(hours: 24),
  }) {
    return _platform.purgeStaleSessions(maxAgeMs: maxAge.inMilliseconds);
  }

  /// Presents the system "save as" dialog so the user can export [pdf]
  /// without requiring storage permissions.
  ///
  /// Returns `true` if the user saved the file, or `false` if cancelled.
  static Future<bool> saveAs(PdfResult pdf, {String? fileName}) {
    final sanitized = PdfWriter.sanitizeFileName(
      fileName ?? _basename(pdf.path),
    );
    return _platform.saveAs(pdfPath: pdf.path, fileName: sanitized);
  }

  static String _basename(String path) {
    final idx = math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
    return idx >= 0 ? path.substring(idx + 1) : path;
  }
}

/// Manages an ordered list of captured or picked pages and exports them to PDF.
class PageBindSession {
  PageBindSession._({
    required PageBindPlatform platform,
    required PageBindConfig config,
    required String sessionId,
    required String sessionDir,
  })  : _platform = platform,
        _config = config,
        _sessionId = sessionId,
        _sessionDir = sessionDir;

  final PageBindPlatform _platform;
  final PageBindConfig _config;
  final String _sessionId;
  final String _sessionDir;

  final List<PageItem> _items = <PageItem>[];
  final StreamController<List<PageItem>> _changesController =
      StreamController<List<PageItem>>.broadcast();

  bool _disposed = false;
  Future<void> Function()? _activePdfCancel;

  /// Unmodifiable view of the current pages in order.
  List<PageItem> get items => List<PageItem>.unmodifiable(_items);

  /// Broadcast stream emitting the updated item list whenever items are added,
  /// removed, reordered, rotated, or have their compression updated.
  Stream<List<PageItem>> get changes => _changesController.stream;

  /// Whether [dispose] has been called on this session.
  bool get isDisposed => _disposed;

  /// Opens the system camera to capture a single page.
  ///
  /// Returns a 1-element list on capture, or an empty list if cancelled.
  Future<List<PageItem>> captureFromCamera({Compression? compression}) async {
    _ensureNotDisposed();
    _ensureCapacityFor(1);

    final nativeItems = await _platform.captureFromCamera(sessionId: _sessionId);
    if (nativeItems.isEmpty) return const <PageItem>[];

    final added = _appendNativeItems(nativeItems, compression: compression);
    _emitChanges();
    return added;
  }

  /// Opens the system photo picker for multi-image selection.
  ///
  /// Returns [AddResult.empty] if the user cancels.
  Future<AddResult> pickImages({int? limit, Compression? compression}) async {
    _ensureNotDisposed();
    final effectiveLimit = _effectiveRemainingLimit(limit);
    if (effectiveLimit <= 0) {
      throw const PageBindException(
        PageBindErrorCode.fileTooLarge,
        'Session item limit has been reached.',
      );
    }

    final res = await _platform.pickImages(
      sessionId: _sessionId,
      limit: effectiveLimit,
    );
    return _processAddResult(res, compression: compression);
  }

  /// Opens the system document picker for selecting image files.
  ///
  /// Returns [AddResult.empty] if the user cancels.
  Future<AddResult> pickFiles({int? limit, Compression? compression}) async {
    _ensureNotDisposed();
    final effectiveLimit = _effectiveRemainingLimit(limit);
    if (effectiveLimit <= 0) {
      throw const PageBindException(
        PageBindErrorCode.fileTooLarge,
        'Session item limit has been reached.',
      );
    }

    final res = await _platform.pickFiles(
      sessionId: _sessionId,
      limit: effectiveLimit,
    );
    return _processAddResult(res, compression: compression);
  }

  /// Recovers any camera capture lost during an Android process restart and
  /// appends it to this session.
  Future<List<PageItem>> recoverLostData({Compression? compression}) async {
    _ensureNotDisposed();
    final nativeItems = await _platform.recoverLostData(sessionId: _sessionId);
    if (nativeItems.isEmpty) return const <PageItem>[];

    final remaining = _config.maxItems - _items.length;
    if (remaining <= 0) return const <PageItem>[];

    final added = _appendNativeItems(
      nativeItems.take(remaining).toList(),
      compression: compression,
    );
    _emitChanges();
    return added;
  }

  /// Moves an item from index [from] to index [to].
  void move({required int from, required int to}) {
    _ensureNotDisposed();
    if (from < 0 || from >= _items.length || to < 0 || to >= _items.length) {
      throw RangeError('Invalid move indices: from=$from, to=$to');
    }
    if (from == to) return;
    final item = _items.removeAt(from);
    _items.insert(to, item);
    _emitChanges();
  }

  /// Rotates the item with [itemId] clockwise by [quarterTurns] (90° steps).
  ///
  /// Updates [PageItem.rotation] and swaps [PageItem.width]/[PageItem.height]
  /// when rotated by an odd number of quarter turns.
  void rotate(String itemId, {int quarterTurns = 1}) {
    _ensureNotDisposed();
    final index = _indexOfId(itemId);
    final item = _items[index];
    final normalizedDelta = ((quarterTurns % 4) + 4) % 4;
    if (normalizedDelta == 0) return;

    final nextRotation = (item.rotation + normalizedDelta) % 4;
    final swapDimensions = normalizedDelta.isOdd;
    _items[index] = item.copyWith(
      rotation: nextRotation,
      width: swapDimensions ? item.height : item.width,
      height: swapDimensions ? item.width : item.height,
    );
    _emitChanges();
  }

  /// Sets or clears a per-item [Compression] override.
  ///
  /// Passing `null` reverts the item to the session default compression.
  void setCompression(String itemId, Compression? compression) {
    _ensureNotDisposed();
    final index = _indexOfId(itemId);
    final item = _items[index];
    final effective = compression ?? _config.compression;
    _items[index] = item.copyWith(
      compressionOverride: compression,
      clearCompressionOverride: compression == null,
      estimatedBytes: _estimateCompressedBytes(
        item.width,
        item.height,
        effective,
      ),
    );
    _emitChanges();
  }

  /// Removes the item with [itemId] and deletes its cached files.
  Future<void> remove(String itemId) async {
    _ensureNotDisposed();
    final index = _indexOfId(itemId);
    _items.removeAt(index);
    _emitChanges();
    await _platform.removeItem(sessionId: _sessionId, itemId: itemId);
  }

  /// Removes all items from the session and deletes their cached files.
  Future<void> clear() async {
    _ensureNotDisposed();
    if (_items.isEmpty) return;
    _items.clear();
    _emitChanges();
    await _platform.clearSession(sessionId: _sessionId);
  }

  /// Generates a PDF from the current session items in order.
  ///
  /// Throws [PageBindException] synchronously if the session is disposed or empty.
  PdfTask createPdf({PdfOptions options = const PdfOptions()}) {
    _ensureNotDisposed();
    if (_items.isEmpty) {
      throw const PageBindException(
        PageBindErrorCode.emptySession,
        'Cannot create a PDF from an empty session.',
      );
    }

    final snapshot = List<PageItem>.unmodifiable(_items);
    final total = snapshot.length;
    final progressController = StreamController<PdfProgress>.broadcast();
    final completer = Completer<PdfResult>();

    var cancelled = false;
    SendPort? isolateControlPort;

    Future<void> cancel() async {
      if (cancelled || completer.isCompleted) return;
      cancelled = true;
      isolateControlPort?.send('cancel');
    }

    _activePdfCancel = cancel;

    Future<void> run() async {
      try {
        final prepared = <PdfImageInput>[];
        for (var i = 0; i < total; i++) {
          if (cancelled || _disposed) {
            throw const PageBindException(
              PageBindErrorCode.cancelled,
              'PDF creation was cancelled.',
            );
          }

          final item = snapshot[i];
          final compression = item.compressionOverride ?? _config.compression;
          final preparedImage = await _platform.prepareImageForPdf(
            sessionId: _sessionId,
            itemId: item.id,
            rotationQuarterTurns: item.rotation,
            compression: compression,
          );

          prepared.add(
            PdfImageInput(
              jpegPath: preparedImage.jpegPath,
              width: preparedImage.width,
              height: preparedImage.height,
            ),
          );

          if (!progressController.isClosed) {
            // First 50% of progress per item is native preparation, or report
            // preparation step cleanly up to total.
            progressController.add(
              PdfProgress(
                done: i + 1,
                total: total,
                currentItemId: item.id,
              ),
            );
          }
        }

        if (cancelled || _disposed) {
          throw const PageBindException(
            PageBindErrorCode.cancelled,
            'PDF creation was cancelled.',
          );
        }

        final sanitizedName = PdfWriter.sanitizeFileName(options.fileName);
        final outputPath = '$_sessionDir/$sanitizedName';

        final result = await _writePdfInIsolate(
          images: prepared,
          outputPath: outputPath,
          options: options,
          onControlPort: (port) {
            isolateControlPort = port;
            if (cancelled || _disposed) {
              port.send('cancel');
            }
          },
        );

        if (cancelled || _disposed) {
          throw const PageBindException(
            PageBindErrorCode.cancelled,
            'PDF creation was cancelled.',
          );
        }

        completer.complete(result);
      } catch (e, st) {
        if (!completer.isCompleted) {
          if (e is PageBindException) {
            completer.completeError(e, st);
          } else {
            completer.completeError(
              const PageBindException(
                PageBindErrorCode.unknown,
                'Failed to create PDF.',
              ),
              st,
            );
          }
        }
      } finally {
        if (identical(_activePdfCancel, cancel)) {
          _activePdfCancel = null;
        }
        await progressController.close();
      }
    }

    unawaited(run());

    return PdfTask(
      progress: progressController.stream,
      result: completer.future,
      onCancel: cancel,
    );
  }

  /// Disposes the session and deletes all temporary files and generated PDFs.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _activePdfCancel?.call();
    _items.clear();
    await _changesController.close();
    await _platform.disposeSession(sessionId: _sessionId);
  }

  AddResult _processAddResult(
    NativeAddResult nativeResult, {
    Compression? compression,
  }) {
    final remaining = _config.maxItems - _items.length;
    final accepted = nativeResult.added.take(math.max(0, remaining)).toList();
    final overflow = nativeResult.added.skip(math.max(0, remaining)).toList();

    final addedItems = _appendNativeItems(accepted, compression: compression);
    final rejected = <RejectedItem>[
      ...nativeResult.rejected,
      for (final item in overflow)
        RejectedItem(
          displayName: item.displayName,
          reason: 'Session item limit (${_config.maxItems}) reached.',
          code: PageBindErrorCode.fileTooLarge,
        ),
    ];

    if (addedItems.isNotEmpty) {
      _emitChanges();
    }
    return AddResult(added: addedItems, rejected: rejected);
  }

  List<PageItem> _appendNativeItems(
    List<NativePageItem> nativeItems, {
    Compression? compression,
  }) {
    final effectiveCompression = compression ?? _config.compression;
    final added = <PageItem>[];
    for (final n in nativeItems) {
      final item = PageItem(
        id: n.id,
        source: n.source,
        displayName: n.displayName,
        thumbnailPath: n.thumbnailPath,
        width: n.width,
        height: n.height,
        originalBytes: n.originalBytes,
        estimatedBytes: _estimateCompressedBytes(
          n.width,
          n.height,
          effectiveCompression,
        ),
        rotation: 0,
        compressionOverride: compression,
      );
      _items.add(item);
      added.add(item);
    }
    return added;
  }

  int _effectiveRemainingLimit(int? requestedLimit) {
    final remaining = _config.maxItems - _items.length;
    if (remaining <= 0) return 0;
    if (requestedLimit == null) return remaining;
    return math.min(requestedLimit, remaining);
  }

  void _ensureCapacityFor(int count) {
    if (_items.length + count > _config.maxItems) {
      throw PageBindException(
        PageBindErrorCode.fileTooLarge,
        'Cannot exceed maximum of ${_config.maxItems} items per session.',
      );
    }
  }

  int _indexOfId(String itemId) {
    final index = _items.indexWhere((e) => e.id == itemId);
    if (index < 0) {
      throw ArgumentError.value(itemId, 'itemId', 'Item not found in session');
    }
    return index;
  }

  void _ensureNotDisposed() {
    if (_disposed) {
      throw const PageBindException(
        PageBindErrorCode.sessionDisposed,
        'PageBindSession has already been disposed.',
      );
    }
  }

  void _emitChanges() {
    if (!_changesController.isClosed) {
      _changesController.add(List<PageItem>.unmodifiable(_items));
    }
  }

  static int _estimateCompressedBytes(
    int width,
    int height,
    Compression compression,
  ) {
    final longest = math.max(width, height);
    var targetW = width.toDouble();
    var targetH = height.toDouble();
    final maxEdge = compression.maxLongestEdgePx;
    if (maxEdge != null && longest > maxEdge && longest > 0) {
      final scale = maxEdge / longest;
      targetW *= scale;
      targetH *= scale;
    }
    final pixels = targetW * targetH;
    // Heuristic: ~0.08 to ~0.35 bytes/pixel for typical document JPEGs.
    final qualityFactor = 0.04 + (compression.quality / 100.0) * 0.28;
    final colorFactor = compression.grayscale ? 0.65 : 1.0;
    return math.max(4096, (pixels * qualityFactor * colorFactor).round());
  }

  static Future<PdfResult> _writePdfInIsolate({
    required List<PdfImageInput> images,
    required String outputPath,
    required PdfOptions options,
    required void Function(SendPort controlPort) onControlPort,
  }) async {
    final receivePort = ReceivePort();
    final completer = Completer<PdfResult>();

    final params = _PdfIsolateParams(
      replyPort: receivePort.sendPort,
      images: images,
      outputPath: outputPath,
      pageSizeName: options.pageSize.name,
      pageWidthPt: options.pageSize.widthPt,
      pageHeightPt: options.pageSize.heightPt,
      orientation: options.orientation,
      margin: options.margin,
      fit: options.fit,
      fileName: options.fileName,
    );

    late StreamSubscription<Object?> sub;
    sub = receivePort.listen((message) {
      if (message is SendPort) {
        onControlPort(message);
      } else if (message is _PdfIsolateSuccess) {
        completer.complete(message.result);
        unawaited(sub.cancel());
        receivePort.close();
      } else if (message is _PdfIsolateError) {
        completer.completeError(
          PageBindException(message.code, message.message),
        );
        unawaited(sub.cancel());
        receivePort.close();
      }
    });

    await Isolate.spawn(_pdfIsolateEntry, params);
    return completer.future;
  }
}

class _PdfIsolateParams {
  const _PdfIsolateParams({
    required this.replyPort,
    required this.images,
    required this.outputPath,
    required this.pageSizeName,
    required this.pageWidthPt,
    required this.pageHeightPt,
    required this.orientation,
    required this.margin,
    required this.fit,
    required this.fileName,
  });

  final SendPort replyPort;
  final List<PdfImageInput> images;
  final String outputPath;
  final String pageSizeName;
  final double pageWidthPt;
  final double pageHeightPt;
  final PageOrientation orientation;
  final double margin;
  final PageFit fit;
  final String fileName;
}

class _PdfIsolateSuccess {
  const _PdfIsolateSuccess(this.result);
  final PdfResult result;
}

class _PdfIsolateError {
  const _PdfIsolateError(this.code, this.message);
  final PageBindErrorCode code;
  final String message;
}

Future<void> _pdfIsolateEntry(_PdfIsolateParams params) async {
  final controlPort = ReceivePort();
  params.replyPort.send(controlPort.sendPort);

  var cancelled = false;
  final sub = controlPort.listen((msg) {
    if (msg == 'cancel') {
      cancelled = true;
    }
  });

  try {
    final pageSize = switch (params.pageSizeName) {
      'a4' => PageSize.a4,
      'letter' => PageSize.letter,
      'legal' => PageSize.legal,
      'fitImage' => PageSize.fitImage,
      _ => PageSize.custom(params.pageWidthPt, params.pageHeightPt),
    };

    final result = await PdfWriter.writePdf(
      images: params.images,
      outputPath: params.outputPath,
      options: PdfOptions(
        pageSize: pageSize,
        orientation: params.orientation,
        margin: params.margin,
        fit: params.fit,
        fileName: params.fileName,
      ),
      isCancelled: () => cancelled,
    );
    params.replyPort.send(_PdfIsolateSuccess(result));
  } on PageBindException catch (e) {
    params.replyPort.send(_PdfIsolateError(e.code, e.message));
  } catch (_) {
    params.replyPort.send(
      const _PdfIsolateError(
        PageBindErrorCode.unknown,
        'Unexpected error writing PDF.',
      ),
    );
  } finally {
    await sub.cancel();
    controlPort.close();
  }
}
