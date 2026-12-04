import 'package:flutter/services.dart';

import 'models.dart';

/// Raw item metadata returned from the native platform layer.
class NativePageItem {
  const NativePageItem({
    required this.id,
    required this.source,
    required this.displayName,
    required this.thumbnailPath,
    required this.width,
    required this.height,
    required this.originalBytes,
  });

  factory NativePageItem.fromMap(Map<Object?, Object?> map) {
    return NativePageItem(
      id: map['id']! as String,
      source: _parseSource(map['source']! as String),
      displayName: map['displayName']! as String,
      thumbnailPath: map['thumbnailPath']! as String,
      width: (map['width']! as num).toInt(),
      height: (map['height']! as num).toInt(),
      originalBytes: (map['originalBytes']! as num).toInt(),
    );
  }

  final String id;
  final PageSource source;
  final String displayName;
  final String thumbnailPath;
  final int width;
  final int height;
  final int originalBytes;

  static PageSource _parseSource(String value) {
    for (final s in PageSource.values) {
      if (s.name == value) return s;
    }
    return PageSource.documentPicker;
  }
}

/// Result of preparing a single image natively for PDF embedding.
class NativePreparedImage {
  const NativePreparedImage({
    required this.jpegPath,
    required this.width,
    required this.height,
    required this.sizeBytes,
  });

  factory NativePreparedImage.fromMap(Map<Object?, Object?> map) {
    return NativePreparedImage(
      jpegPath: map['jpegPath']! as String,
      width: (map['width']! as num).toInt(),
      height: (map['height']! as num).toInt(),
      sizeBytes: (map['sizeBytes']! as num).toInt(),
    );
  }

  final String jpegPath;
  final int width;
  final int height;
  final int sizeBytes;
}

/// Session creation response from the native layer.
class NativeSessionInfo {
  const NativeSessionInfo({
    required this.sessionId,
    required this.sessionDir,
  });

  final String sessionId;
  final String sessionDir;
}

/// Native picker response containing accepted and rejected items.
class NativeAddResult {
  const NativeAddResult({
    required this.added,
    required this.rejected,
  });

  final List<NativePageItem> added;
  final List<RejectedItem> rejected;
}

/// Abstract platform interface for `pagebind`, allowing clean unit testing
/// without third-party mocking packages.
abstract class PageBindPlatform {
  /// Creates a native session directory and returns its identifiers.
  Future<NativeSessionInfo> createSession({
    required int maxInputBytesPerFile,
    required int maxPixelDimension,
    required int staleSessionMaxAgeMs,
  });

  /// Launches the system camera and returns 0 or 1 captured items.
  Future<List<NativePageItem>> captureFromCamera({
    required String sessionId,
  });

  /// Launches the system photo picker.
  Future<NativeAddResult> pickImages({
    required String sessionId,
    int? limit,
  });

  /// Launches the system document picker for images.
  Future<NativeAddResult> pickFiles({
    required String sessionId,
    int? limit,
  });

  /// Returns whether Android lost camera data from a previous process death.
  Future<bool> hasLostData();

  /// Recovers any lost camera capture into [sessionId].
  Future<List<NativePageItem>> recoverLostData({
    required String sessionId,
  });

  /// Decodes, rotates, resizes, and JPEG-encodes an item for PDF embedding.
  Future<NativePreparedImage> prepareImageForPdf({
    required String sessionId,
    required String itemId,
    required int rotationQuarterTurns,
    required Compression compression,
  });

  /// Deletes cached files for [itemId] in [sessionId].
  Future<void> removeItem({
    required String sessionId,
    required String itemId,
  });

  /// Deletes all item files in [sessionId] while keeping the session alive.
  Future<void> clearSession({required String sessionId});

  /// Deletes the entire [sessionId] directory.
  Future<void> disposeSession({required String sessionId});

  /// Purges un-disposed sessions older than [maxAgeMs].
  Future<int> purgeStaleSessions({required int maxAgeMs});

  /// Opens the system "save as" dialog for [pdfPath].
  Future<bool> saveAs({
    required String pdfPath,
    required String fileName,
  });
}

/// Hand-written typed [MethodChannel] implementation of [PageBindPlatform].
class MethodChannelPageBind implements PageBindPlatform {
  /// Creates a [MethodChannelPageBind].
  MethodChannelPageBind([MethodChannel? channel])
      : _channel = channel ?? const MethodChannel('dev.pagebind.pagebind/methods');

  final MethodChannel _channel;

  Future<T> _invoke<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      final result = await _channel.invokeMethod<T>(method, arguments);
      return result as T;
    } on PlatformException catch (e) {
      throw PageBindException(
        _parseErrorCode(e.code),
        e.message ?? 'Platform error',
      );
    }
  }

  @override
  Future<NativeSessionInfo> createSession({
    required int maxInputBytesPerFile,
    required int maxPixelDimension,
    required int staleSessionMaxAgeMs,
  }) async {
    final map = await _invoke<Map<Object?, Object?>>('createSession', {
      'maxInputBytesPerFile': maxInputBytesPerFile,
      'maxPixelDimension': maxPixelDimension,
      'staleSessionMaxAgeMs': staleSessionMaxAgeMs,
    });
    return NativeSessionInfo(
      sessionId: map['sessionId']! as String,
      sessionDir: map['sessionDir']! as String,
    );
  }

  @override
  Future<List<NativePageItem>> captureFromCamera({
    required String sessionId,
  }) async {
    final list = await _invoke<List<Object?>>('captureFromCamera', {
      'sessionId': sessionId,
    });
    return list
        .cast<Map<Object?, Object?>>()
        .map(NativePageItem.fromMap)
        .toList();
  }

  @override
  Future<NativeAddResult> pickImages({
    required String sessionId,
    int? limit,
  }) async {
    final map = await _invoke<Map<Object?, Object?>>('pickImages', {
      'sessionId': sessionId,
      'limit': limit,
    });
    return _parseAddResult(map);
  }

  @override
  Future<NativeAddResult> pickFiles({
    required String sessionId,
    int? limit,
  }) async {
    final map = await _invoke<Map<Object?, Object?>>('pickFiles', {
      'sessionId': sessionId,
      'limit': limit,
    });
    return _parseAddResult(map);
  }

  @override
  Future<bool> hasLostData() async {
    return await _invoke<bool>('hasLostData');
  }

  @override
  Future<List<NativePageItem>> recoverLostData({
    required String sessionId,
  }) async {
    final list = await _invoke<List<Object?>>('recoverLostData', {
      'sessionId': sessionId,
    });
    return list
        .cast<Map<Object?, Object?>>()
        .map(NativePageItem.fromMap)
        .toList();
  }

  @override
  Future<NativePreparedImage> prepareImageForPdf({
    required String sessionId,
    required String itemId,
    required int rotationQuarterTurns,
    required Compression compression,
  }) async {
    final map = await _invoke<Map<Object?, Object?>>('prepareImageForPdf', {
      'sessionId': sessionId,
      'itemId': itemId,
      'rotationQuarterTurns': rotationQuarterTurns,
      'compression': compression.toMap(),
    });
    return NativePreparedImage.fromMap(map);
  }

  @override
  Future<void> removeItem({
    required String sessionId,
    required String itemId,
  }) async {
    await _invoke<void>('removeItem', {
      'sessionId': sessionId,
      'itemId': itemId,
    });
  }

  @override
  Future<void> clearSession({required String sessionId}) async {
    await _invoke<void>('clearSession', {'sessionId': sessionId});
  }

  @override
  Future<void> disposeSession({required String sessionId}) async {
    await _invoke<void>('disposeSession', {'sessionId': sessionId});
  }

  @override
  Future<int> purgeStaleSessions({required int maxAgeMs}) async {
    return await _invoke<int>('purgeStaleSessions', {'maxAgeMs': maxAgeMs});
  }

  @override
  Future<bool> saveAs({
    required String pdfPath,
    required String fileName,
  }) async {
    return await _invoke<bool>('saveAs', {
      'pdfPath': pdfPath,
      'fileName': fileName,
    });
  }

  static NativeAddResult _parseAddResult(Map<Object?, Object?> map) {
    final addedList = (map['added'] as List<Object?>? ?? const <Object?>[])
        .cast<Map<Object?, Object?>>()
        .map(NativePageItem.fromMap)
        .toList();
    final rejectedList =
        (map['rejected'] as List<Object?>? ?? const <Object?>[])
            .cast<Map<Object?, Object?>>()
            .map((r) => RejectedItem(
                  displayName: r['displayName']! as String,
                  reason: r['reason']! as String,
                  code: _parseErrorCode(r['code'] as String? ?? 'unknown'),
                ))
            .toList();
    return NativeAddResult(added: addedList, rejected: rejectedList);
  }

  static PageBindErrorCode _parseErrorCode(String code) {
    for (final value in PageBindErrorCode.values) {
      if (value.name == code) return value;
    }
    return PageBindErrorCode.unknown;
  }
}
