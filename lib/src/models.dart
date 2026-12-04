import 'dart:async';

/// Error codes thrown by [PageBindException].
enum PageBindErrorCode {
  /// Camera access was refused by the user.
  permissionDenied,

  /// No camera hardware or camera app is available on the device.
  cameraUnavailable,

  /// Another camera or picker request is already active.
  requestInProgress,

  /// The file format is unsupported or cannot be decoded.
  unsupportedFormat,

  /// The input file exceeds the configured byte or pixel dimension limit.
  fileTooLarge,

  /// A file from a cloud or document provider could not be read.
  readFailed,

  /// Not enough storage space is available for the output PDF.
  insufficientStorage,

  /// The PDF creation task was cancelled.
  cancelled,

  /// An operation was attempted on a disposed [PageBindSession].
  sessionDisposed,

  /// PDF creation was requested on a session with no items.
  emptySession,

  /// An unexpected platform or I/O error occurred.
  unknown,
}

/// Exception thrown by `pagebind` operations.
///
/// Messages never include local file paths to protect user privacy.
class PageBindException implements Exception {
  /// Creates a [PageBindException] with the given [code] and [message].
  const PageBindException(this.code, this.message);

  /// Machine-readable error category.
  final PageBindErrorCode code;

  /// Human-readable description without sensitive file paths.
  final String message;

  @override
  String toString() => 'PageBindException(${code.name}): $message';
}

/// Named compression presets for [Compression].
enum CompressionPreset {
  /// Longest edge 1240 px, JPEG quality 60. Best for strict upload limits.
  small,

  /// Longest edge 1754 px (~150 DPI on A4), JPEG quality 75. Default preset.
  balanced,

  /// Longest edge 2480 px, JPEG quality 85. Best for small print.
  high,

  /// No resize, JPEG quality 92. Quality first.
  original,

  /// Custom longest edge, quality, and grayscale settings.
  custom,
}

/// Image compression configuration applied when preparing pages for the PDF.
class Compression {
  const Compression._({
    required this.preset,
    required this.maxLongestEdgePx,
    required this.quality,
    required this.grayscale,
  });

  /// Longest edge 1240 px, JPEG quality 60.
  const Compression.small({bool grayscale = false})
      : this._(
          preset: CompressionPreset.small,
          maxLongestEdgePx: 1240,
          quality: 60,
          grayscale: grayscale,
        );

  /// Longest edge 1754 px (~150 DPI on A4), JPEG quality 75.
  const Compression.balanced({bool grayscale = false})
      : this._(
          preset: CompressionPreset.balanced,
          maxLongestEdgePx: 1754,
          quality: 75,
          grayscale: grayscale,
        );

  /// Longest edge 2480 px, JPEG quality 85.
  const Compression.high({bool grayscale = false})
      : this._(
          preset: CompressionPreset.high,
          maxLongestEdgePx: 2480,
          quality: 85,
          grayscale: grayscale,
        );

  /// No resize, JPEG quality 92.
  const Compression.original({bool grayscale = false})
      : this._(
          preset: CompressionPreset.original,
          maxLongestEdgePx: null,
          quality: 92,
          grayscale: grayscale,
        );

  /// Custom compression parameters.
  ///
  /// [quality] must be between 1 and 100 inclusive.
  /// [maxLongestEdgePx], if non-null, must be positive.
  const Compression.custom({
    this.maxLongestEdgePx,
    this.quality = 75,
    this.grayscale = false,
  })  : preset = CompressionPreset.custom,
        assert(quality >= 1 && quality <= 100, 'quality must be 1..100'),
        assert(
          maxLongestEdgePx == null || maxLongestEdgePx > 0,
          'maxLongestEdgePx must be positive',
        );

  /// The selected preset.
  final CompressionPreset preset;

  /// Maximum length of the longest image edge in pixels, or `null` for no resize.
  final int? maxLongestEdgePx;

  /// JPEG encoding quality from 1 to 100.
  final int quality;

  /// Whether to encode the output image as grayscale.
  final bool grayscale;

  /// Serializes this configuration for platform channel transport.
  Map<String, Object?> toMap() => <String, Object?>{
        'preset': preset.name,
        'maxLongestEdgePx': maxLongestEdgePx,
        'quality': quality,
        'grayscale': grayscale,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Compression &&
          preset == other.preset &&
          maxLongestEdgePx == other.maxLongestEdgePx &&
          quality == other.quality &&
          grayscale == other.grayscale;

  @override
  int get hashCode =>
      Object.hash(preset, maxLongestEdgePx, quality, grayscale);
}

/// Configuration for a [PageBindSession].
class PageBindConfig {
  /// Creates a session configuration.
  const PageBindConfig({
    this.compression = const Compression.balanced(),
    this.maxItems = 30,
    this.maxInputBytesPerFile = 25 * 1024 * 1024,
    this.maxPixelDimension = 16000,
    this.staleSessionMaxAge = const Duration(hours: 24),
  })  : assert(maxItems > 0, 'maxItems must be positive'),
        assert(maxInputBytesPerFile > 0, 'maxInputBytesPerFile must be positive'),
        assert(maxPixelDimension > 0, 'maxPixelDimension must be positive');

  /// Default compression applied to items without a per-item override.
  final Compression compression;

  /// Maximum number of items allowed in the session.
  final int maxItems;

  /// Maximum allowed byte size per input file.
  final int maxInputBytesPerFile;

  /// Maximum allowed width or height in pixels per input image.
  final int maxPixelDimension;

  /// Age threshold after which un-disposed cache sessions are purged on startup.
  final Duration staleSessionMaxAge;
}

/// Where a [PageItem] originated from.
enum PageSource {
  /// Captured from the system camera.
  camera,

  /// Selected from the system photo picker.
  photoPicker,

  /// Selected from the system document picker.
  documentPicker,

  /// Recovered after an Android process restart while the camera was open.
  recovered,
}

/// An image page managed within a [PageBindSession].
class PageItem {
  /// Creates a [PageItem].
  const PageItem({
    required this.id,
    required this.source,
    required this.displayName,
    required this.thumbnailPath,
    required this.width,
    required this.height,
    required this.originalBytes,
    required this.estimatedBytes,
    this.rotation = 0,
    this.compressionOverride,
  });

  /// Unique identifier within the session.
  final String id;

  /// Source from which the item was acquired.
  final PageSource source;

  /// Sanitized display name (e.g. `IMG_001.jpg`).
  final String displayName;

  /// Local path to a small JPEG thumbnail in the app-private session cache.
  final String thumbnailPath;

  /// Effective width in pixels after accounting for [rotation].
  final int width;

  /// Effective height in pixels after accounting for [rotation].
  final int height;

  /// Byte size of the original input file.
  final int originalBytes;

  /// Estimated compressed JPEG byte size for the PDF.
  final int estimatedBytes;

  /// Clockwise rotation in quarter turns (`0`, `1`, `2`, or `3`).
  final int rotation;

  /// Optional per-item compression override, or `null` to use session default.
  final Compression? compressionOverride;

  /// Returns a copy of this item with updated fields.
  PageItem copyWith({
    int? width,
    int? height,
    int? estimatedBytes,
    int? rotation,
    Compression? compressionOverride,
    bool clearCompressionOverride = false,
  }) {
    return PageItem(
      id: id,
      source: source,
      displayName: displayName,
      thumbnailPath: thumbnailPath,
      width: width ?? this.width,
      height: height ?? this.height,
      originalBytes: originalBytes,
      estimatedBytes: estimatedBytes ?? this.estimatedBytes,
      rotation: rotation ?? this.rotation,
      compressionOverride: clearCompressionOverride
          ? null
          : (compressionOverride ?? this.compressionOverride),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PageItem &&
          id == other.id &&
          source == other.source &&
          displayName == other.displayName &&
          thumbnailPath == other.thumbnailPath &&
          width == other.width &&
          height == other.height &&
          originalBytes == other.originalBytes &&
          estimatedBytes == other.estimatedBytes &&
          rotation == other.rotation &&
          compressionOverride == other.compressionOverride;

  @override
  int get hashCode => Object.hash(
        id,
        source,
        displayName,
        thumbnailPath,
        width,
        height,
        originalBytes,
        estimatedBytes,
        rotation,
        compressionOverride,
      );
}

/// Describes a file that was rejected during a multi-selection import.
class RejectedItem {
  /// Creates a [RejectedItem].
  const RejectedItem({
    required this.displayName,
    required this.reason,
    required this.code,
  });

  /// Display name of the rejected file.
  final String displayName;

  /// Human-readable rejection reason (without file paths).
  final String reason;

  /// Machine-readable error code for the rejection.
  final PageBindErrorCode code;
}

/// Result of a picker operation containing both accepted and rejected items.
class AddResult {
  /// Creates an [AddResult].
  const AddResult({
    required this.added,
    required this.rejected,
  });

  /// Empty result returned when the user cancels a picker.
  static const AddResult empty = AddResult(
    added: <PageItem>[],
    rejected: <RejectedItem>[],
  );

  /// Items successfully imported into the session.
  final List<PageItem> added;

  /// Items rejected due to format, size, or read errors.
  final List<RejectedItem> rejected;
}

/// Target page size for generated PDF pages.
class PageSize {
  const PageSize._({
    required this.name,
    required this.widthPt,
    required this.heightPt,
  });

  /// ISO A4 (595.28 x 841.89 pt).
  static const PageSize a4 = PageSize._(
    name: 'a4',
    widthPt: 595.28,
    heightPt: 841.89,
  );

  /// US Letter (612 x 792 pt).
  static const PageSize letter = PageSize._(
    name: 'letter',
    widthPt: 612.0,
    heightPt: 792.0,
  );

  /// US Legal (612 x 1008 pt).
  static const PageSize legal = PageSize._(
    name: 'legal',
    widthPt: 612.0,
    heightPt: 1008.0,
  );

  /// Sizes each PDF page to match the image's pixel dimensions (1 px = 1 pt)
  /// plus margins.
  static const PageSize fitImage = PageSize._(
    name: 'fitImage',
    widthPt: 0,
    heightPt: 0,
  );

  /// Custom page dimensions in PDF points (1 pt = 1/72 inch).
  const PageSize.custom(this.widthPt, this.heightPt)
      : name = 'custom',
        assert(widthPt > 0 && heightPt > 0, 'Page dimensions must be positive');

  /// Preset name or `'custom'`.
  final String name;

  /// Portrait width in PDF points (`0` for [fitImage]).
  final double widthPt;

  /// Portrait height in PDF points (`0` for [fitImage]).
  final double heightPt;
}

/// Page orientation mode for PDF generation.
enum PageOrientation {
  /// Automatically chooses portrait or landscape per page to match image aspect ratio.
  auto,

  /// Forces portrait orientation on all pages.
  portrait,

  /// Forces landscape orientation on all pages.
  landscape,
}

/// How an image is fitted inside the page's printable area (page size minus margins).
enum PageFit {
  /// Scales the image proportionally to fit completely inside the printable area.
  contain,

  /// Scales the image proportionally to fill the printable area, clipping overflow.
  cover,

  /// Stretches the image to fill the exact printable area.
  fill,
}

/// Options controlling PDF layout and output file naming.
class PdfOptions {
  /// Creates [PdfOptions].
  const PdfOptions({
    this.pageSize = PageSize.a4,
    this.orientation = PageOrientation.auto,
    this.margin = 24.0,
    this.fit = PageFit.contain,
    this.fileName = 'document.pdf',
  }) : assert(margin >= 0, 'margin must be non-negative');

  /// Target page size.
  final PageSize pageSize;

  /// Page orientation rule.
  final PageOrientation orientation;

  /// Uniform page margin in PDF points (1/72 inch).
  final double margin;

  /// How each image is fitted within the printable area.
  final PageFit fit;

  /// Desired output file name (sanitized automatically).
  final String fileName;
}

/// Progress update emitted by [PdfTask.progress].
class PdfProgress {
  /// Creates a [PdfProgress] event.
  const PdfProgress({
    required this.done,
    required this.total,
    this.currentItemId,
  });

  /// Number of pages processed so far.
  final int done;

  /// Total number of pages to process.
  final int total;

  /// ID of the item currently being processed, if any.
  final String? currentItemId;
}

/// Result of a completed PDF creation task.
class PdfResult {
  /// Creates a [PdfResult].
  const PdfResult({
    required this.path,
    required this.sizeBytes,
    required this.pageCount,
    this.targetMet = true,
  });

  /// Path to the generated PDF file in the app-private session cache.
  final String path;

  /// Final PDF file size in bytes.
  final int sizeBytes;

  /// Total number of pages in the PDF.
  final int pageCount;

  /// Whether any size target was met (always `true` in 1.0).
  final bool targetMet;
}

/// Handle to an in-flight PDF generation task.
class PdfTask {
  /// Creates a [PdfTask].
  PdfTask({
    required this.progress,
    required this.result,
    required Future<void> Function() onCancel,
  }) : _onCancel = onCancel;

  /// Broadcast stream of per-page progress updates.
  final Stream<PdfProgress> progress;

  /// Future that resolves with the [PdfResult] or rejects with [PageBindException].
  final Future<PdfResult> result;

  final Future<void> Function() _onCancel;

  /// Requests cancellation of the PDF task.
  ///
  /// Any temporary output file is deleted and [result] completes with
  /// [PageBindException] (`PageBindErrorCode.cancelled`).
  Future<void> cancel() => _onCancel();
}
