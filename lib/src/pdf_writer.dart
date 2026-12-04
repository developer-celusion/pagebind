import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'models.dart';

/// Parsed JPEG SOF header metadata.
class JpegHeaderInfo {
  /// Creates [JpegHeaderInfo].
  const JpegHeaderInfo({
    required this.width,
    required this.height,
    required this.components,
  });

  /// Image width in pixels.
  final int width;

  /// Image height in pixels.
  final int height;

  /// Color component count (`1` for grayscale, `3` for YCbCr/RGB, `4` for CMYK).
  final int components;
}

/// Input descriptor for a single JPEG page to embed into a PDF.
class PdfImageInput {
  /// Creates a [PdfImageInput].
  const PdfImageInput({
    required this.jpegPath,
    required this.width,
    required this.height,
  });

  /// Path to the prepared JPEG file.
  final String jpegPath;

  /// Pixel width (if 0, parsed from JPEG header).
  final int width;

  /// Pixel height (if 0, parsed from JPEG header).
  final int height;
}

/// Pure-Dart streaming PDF 1.4 writer that embeds JPEG streams directly with
/// `/DCTDecode` (avoiding a second lossy pass) and no identifying metadata.
class PdfWriter {
  PdfWriter._();

  /// Sanitizes a user-supplied output filename to prevent path traversal and
  /// invalid filesystem characters, ensuring a `.pdf` extension.
  static String sanitizeFileName(String raw) {
    var name = raw.trim();
    // Strip any directory components (both / and \).
    final lastSlash = math.max(name.lastIndexOf('/'), name.lastIndexOf('\\'));
    if (lastSlash >= 0) {
      name = name.substring(lastSlash + 1);
    }
    // Remove control characters, reserved characters, and leading dots.
    name = name.replaceAll(RegExp(r'[\x00-\x1F<>:"/\\|?*]'), '_');
    name = name.replaceAll(RegExp(r'\.{2,}'), '.');
    if (name.trim().toLowerCase() == '.pdf') {
      return 'document.pdf';
    }
    while (name.startsWith('.')) {
      name = name.substring(1);
    }
    name = name.trim();
    if (name.isEmpty) {
      return 'document.pdf';
    }
    if (!name.toLowerCase().endsWith('.pdf')) {
      name = '$name.pdf';
    }
    if (name.length > 120) {
      final stem = name.substring(0, name.length - 4);
      name = '${stem.substring(0, math.min(stem.length, 116))}.pdf';
    }
    return name;
  }

  /// Parses width, height, and component count from a JPEG byte stream.
  static JpegHeaderInfo parseJpegHeader(Uint8List bytes) {
    if (bytes.length < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8) {
      throw const PageBindException(
        PageBindErrorCode.unsupportedFormat,
        'Prepared image is not a valid JPEG stream.',
      );
    }

    var offset = 2;
    while (offset + 3 < bytes.length) {
      if (bytes[offset] != 0xFF) {
        offset++;
        continue;
      }
      // Skip fill 0xFF bytes.
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) break;

      final marker = bytes[offset];
      offset++;

      // Standalone markers without length.
      if (marker == 0xD8 ||
          marker == 0xD9 ||
          marker == 0x01 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      // Start of Scan (0xDA) — stop before entropy-coded data.
      if (marker == 0xDA) {
        break;
      }

      if (offset + 1 >= bytes.length) break;
      final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
      if (segmentLength < 2 || offset + segmentLength > bytes.length) {
        break;
      }

      // SOF0 (0xC0), SOF1 (0xC1), SOF2 (0xC2), SOF3 (0xC3)
      if (marker >= 0xC0 && marker <= 0xC3) {
        if (segmentLength >= 8) {
          final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
          final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
          final components = bytes[offset + 7];
          if (width > 0 && height > 0) {
            return JpegHeaderInfo(
              width: width,
              height: height,
              components: components,
            );
          }
        }
      }

      offset += segmentLength;
    }

    throw const PageBindException(
      PageBindErrorCode.unsupportedFormat,
      'Could not read JPEG frame dimensions.',
    );
  }

  /// Writes a valid PDF 1.4 document from [images] to [outputPath] atomically
  /// via a temporary file, checking [isCancelled] before each page.
  static Future<PdfResult> writePdf({
    required List<PdfImageInput> images,
    required String outputPath,
    required PdfOptions options,
    bool Function()? isCancelled,
    void Function(int done, int total)? onPageWritten,
  }) async {
    if (images.isEmpty) {
      throw const PageBindException(
        PageBindErrorCode.emptySession,
        'Cannot create a PDF with zero pages.',
      );
    }

    final tempPath = '$outputPath.tmp';
    final tempFile = File(tempPath);
    RandomAccessFile? raf;

    try {
      await tempFile.parent.create(recursive: true);
      raf = await tempFile.open(mode: FileMode.write);

      final offsets = <int>[0]; // index 0 is free object 0
      var position = 0;

      Future<void> writeBytes(List<int> data) async {
        await raf!.writeFrom(data);
        position += data.length;
      }

      Future<void> writeAscii(String text) async {
        await writeBytes(ascii.encode(text));
      }

      // PDF header with binary comment bytes (>128) per PDF 1.4 spec.
      await writeBytes(<int>[
        0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34, 0x0A, // %PDF-1.4\n
        0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A, // %âãÏÓ\n
      ]);

      // Object 1: Catalog (written after we know Pages object ID = 2)
      // Object 2: Pages (written at the end once all Page IDs are known)
      // Reserve IDs 1 and 2; page objects start at ID 3.
      // For each page i:
      //   imageObjId   = 3 + i * 3
      //   contentObjId = 4 + i * 3
      //   pageObjId    = 5 + i * 3
      final total = images.length;
      final pageIds = <int>[];

      // Placeholder offsets for obj 1 and obj 2; we'll write obj 1 & 2 after
      // the pages (PDF allows objects in any order as long as xref matches).
      offsets.add(0); // obj 1
      offsets.add(0); // obj 2

      for (var i = 0; i < total; i++) {
        if (isCancelled != null && isCancelled()) {
          throw const PageBindException(
            PageBindErrorCode.cancelled,
            'PDF creation was cancelled.',
          );
        }

        final imageInput = images[i];
        final jpegFile = File(imageInput.jpegPath);
        if (!await jpegFile.exists()) {
          throw const PageBindException(
            PageBindErrorCode.readFailed,
            'Prepared image file is missing.',
          );
        }

        final jpegBytes = await jpegFile.readAsBytes();
        final info = parseJpegHeader(jpegBytes);
        final imgW = imageInput.width > 0 ? imageInput.width : info.width;
        final imgH = imageInput.height > 0 ? imageInput.height : info.height;
        final colorSpace = switch (info.components) {
          1 => '/DeviceGray',
          4 => '/DeviceCMYK',
          _ => '/DeviceRGB',
        };

        final layout = _computePageLayout(
          imgWidthPx: imgW,
          imgHeightPx: imgH,
          options: options,
        );

        final imageObjId = 3 + i * 3;
        final contentObjId = 4 + i * 3;
        final pageObjId = 5 + i * 3;
        pageIds.add(pageObjId);

        // Image XObject
        offsets.add(position);
        await writeAscii(
          '$imageObjId 0 obj\n'
          '<< /Type /XObject /Subtype /Image '
          '/Width $imgW /Height $imgH '
          '/ColorSpace $colorSpace '
          '/BitsPerComponent 8 '
          '/Filter /DCTDecode '
          '/Length ${jpegBytes.length} >>\n'
          'stream\n',
        );
        await writeBytes(jpegBytes);
        await writeAscii('\nendstream\nendobj\n');

        // Page content stream
        final contentStr = _buildContentStream(layout);
        final contentBytes = ascii.encode(contentStr);
        offsets.add(position);
        await writeAscii(
          '$contentObjId 0 obj\n'
          '<< /Length ${contentBytes.length} >>\n'
          'stream\n',
        );
        await writeBytes(contentBytes);
        await writeAscii('\nendstream\nendobj\n');

        // Page object
        offsets.add(position);
        await writeAscii(
          '$pageObjId 0 obj\n'
          '<< /Type /Page /Parent 2 0 R '
          '/MediaBox [0 0 ${_fmt(layout.pageWidth)} ${_fmt(layout.pageHeight)}] '
          '/Resources << /XObject << /Im0 $imageObjId 0 R >> >> '
          '/Contents $contentObjId 0 R >>\n'
          'endobj\n',
        );

        onPageWritten?.call(i + 1, total);
      }

      if (isCancelled != null && isCancelled()) {
        throw const PageBindException(
          PageBindErrorCode.cancelled,
          'PDF creation was cancelled.',
        );
      }

      // Object 1: Catalog
      offsets[1] = position;
      await writeAscii(
        '1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n',
      );

      // Object 2: Pages
      offsets[2] = position;
      final kids = pageIds.map((id) => '$id 0 R').join(' ');
      await writeAscii(
        '2 0 obj\n<< /Type /Pages /Kids [$kids] /Count ${pageIds.length} >>\nendobj\n',
      );

      // Cross-reference table
      final xrefOffset = position;
      await writeAscii('xref\n0 ${offsets.length}\n');
      await writeAscii('0000000000 65535 f \n');
      for (var id = 1; id < offsets.length; id++) {
        final padded = offsets[id].toString().padLeft(10, '0');
        await writeAscii('$padded 00000 n \n');
      }

      // Trailer (no /Info dictionary -> no author, device, or location metadata)
      await writeAscii(
        'trailer\n'
        '<< /Size ${offsets.length} /Root 1 0 R >>\n'
        'startxref\n'
        '$xrefOffset\n'
        '%%EOF\n',
      );

      await raf.flush();
      await raf.close();
      raf = null;

      final outFile = File(outputPath);
      if (await outFile.exists()) {
        await outFile.delete();
      }
      await tempFile.rename(outputPath);

      final sizeBytes = await outFile.length();
      return PdfResult(
        path: outputPath,
        sizeBytes: sizeBytes,
        pageCount: pageIds.length,
        targetMet: true,
      );
    } on FileSystemException catch (e) {
      final msg = e.osError?.message.toLowerCase() ?? '';
      if (msg.contains('space') || msg.contains('disk full')) {
        throw const PageBindException(
          PageBindErrorCode.insufficientStorage,
          'Not enough storage space to write the PDF.',
        );
      }
      throw const PageBindException(
        PageBindErrorCode.readFailed,
        'Failed to write PDF file.',
      );
    } finally {
      if (raf != null) {
        try {
          await raf.close();
        } catch (_) {}
      }
      try {
        if (await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {}
    }
  }

  static _PageLayout _computePageLayout({
    required int imgWidthPx,
    required int imgHeightPx,
    required PdfOptions options,
  }) {
    final margin = options.margin;
    double pageW;
    double pageH;

    if (options.pageSize.name == 'fitImage') {
      pageW = imgWidthPx.toDouble() + margin * 2;
      pageH = imgHeightPx.toDouble() + margin * 2;
      if (options.orientation == PageOrientation.landscape && pageH > pageW) {
        final tmp = pageW;
        pageW = pageH;
        pageH = tmp;
      } else if (options.orientation == PageOrientation.portrait &&
          pageW > pageH) {
        final tmp = pageW;
        pageW = pageH;
        pageH = tmp;
      }
    } else {
      final baseW = options.pageSize.widthPt;
      final baseH = options.pageSize.heightPt;
      final isImgLandscape = imgWidthPx > imgHeightPx;
      final useLandscape = switch (options.orientation) {
        PageOrientation.auto => isImgLandscape,
        PageOrientation.landscape => true,
        PageOrientation.portrait => false,
      };
      pageW = useLandscape ? math.max(baseW, baseH) : math.min(baseW, baseH);
      pageH = useLandscape ? math.min(baseW, baseH) : math.max(baseW, baseH);
    }

    final boxW = math.max(1.0, pageW - margin * 2);
    final boxH = math.max(1.0, pageH - margin * 2);
    final imgAspect = imgWidthPx / imgHeightPx;
    final boxAspect = boxW / boxH;

    double drawW;
    double drawH;
    switch (options.fit) {
      case PageFit.fill:
        drawW = boxW;
        drawH = boxH;
      case PageFit.cover:
        if (imgAspect > boxAspect) {
          drawH = boxH;
          drawW = boxH * imgAspect;
        } else {
          drawW = boxW;
          drawH = boxW / imgAspect;
        }
      case PageFit.contain:
        if (imgAspect > boxAspect) {
          drawW = boxW;
          drawH = boxW / imgAspect;
        } else {
          drawH = boxH;
          drawW = boxH * imgAspect;
        }
    }

    final drawX = margin + (boxW - drawW) / 2.0;
    final drawY = margin + (boxH - drawH) / 2.0;

    return _PageLayout(
      pageWidth: pageW,
      pageHeight: pageH,
      clipX: margin,
      clipY: margin,
      clipW: boxW,
      clipH: boxH,
      drawX: drawX,
      drawY: drawY,
      drawW: drawW,
      drawH: drawH,
      needsClip: options.fit == PageFit.cover,
    );
  }

  static String _buildContentStream(_PageLayout layout) {
    final buf = StringBuffer('q\n');
    if (layout.needsClip) {
      buf.writeln(
        '${_fmt(layout.clipX)} ${_fmt(layout.clipY)} '
        '${_fmt(layout.clipW)} ${_fmt(layout.clipH)} re W n',
      );
    }
    buf.writeln(
      '${_fmt(layout.drawW)} 0 0 ${_fmt(layout.drawH)} '
      '${_fmt(layout.drawX)} ${_fmt(layout.drawY)} cm',
    );
    buf.write('/Im0 Do\nQ');
    return buf.toString();
  }

  static String _fmt(double value) {
    if ((value - value.roundToDouble()).abs() < 0.0001) {
      return value.round().toString();
    }
    return value.toStringAsFixed(2);
  }
}

class _PageLayout {
  const _PageLayout({
    required this.pageWidth,
    required this.pageHeight,
    required this.clipX,
    required this.clipY,
    required this.clipW,
    required this.clipH,
    required this.drawX,
    required this.drawY,
    required this.drawW,
    required this.drawH,
    required this.needsClip,
  });

  final double pageWidth;
  final double pageHeight;
  final double clipX;
  final double clipY;
  final double clipW;
  final double clipH;
  final double drawX;
  final double drawY;
  final double drawW;
  final double drawH;
  final bool needsClip;
}
