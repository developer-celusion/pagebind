import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pagebind/pagebind.dart';
import 'package:pagebind/src/pdf_writer.dart';

/// Builds a minimal valid JPEG byte stream with a SOF0 (or SOF2) frame header.
Uint8List buildSyntheticJpeg({
  required int width,
  required int height,
  int components = 3,
  int sofMarker = 0xC0,
}) {
  return Uint8List.fromList(<int>[
    0xFF, 0xD8, // SOI
    0xFF, 0xE0, 0x00, 0x10, // APP0
    0x4A,
    0x46,
    0x49,
    0x46,
    0x00,
    0x01,
    0x01,
    0x00,
    0x00,
    0x01,
    0x00,
    0x01,
    0x00,
    0x00,
    0xFF, sofMarker, // SOF0 / SOF2
    0x00, 0x08 + components * 3, // length
    0x08, // precision
    (height >> 8) & 0xFF, height & 0xFF,
    (width >> 8) & 0xFF, width & 0xFF,
    components,
    for (var c = 1; c <= components; c++) ...[c, 0x11, 0x00],
    0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, // SOS
    0x00, // dummy scan byte
    0xFF, 0xD9, // EOI
  ]);
}

void main() {
  group('PdfWriter.sanitizeFileName', () {
    test('strips path traversal and directory separators', () {
      expect(PdfWriter.sanitizeFileName('../../etc/passwd'), 'passwd.pdf');
      expect(PdfWriter.sanitizeFileName(r'C:\Users\test\claim'), 'claim.pdf');
      expect(PdfWriter.sanitizeFileName('..hidden..pdf'), 'hidden.pdf');
    });

    test('falls back to document.pdf for empty or dot-only names', () {
      expect(PdfWriter.sanitizeFileName(''), 'document.pdf');
      expect(PdfWriter.sanitizeFileName('   '), 'document.pdf');
      expect(PdfWriter.sanitizeFileName('...'), 'document.pdf');
      expect(PdfWriter.sanitizeFileName('.pdf'), 'document.pdf');
    });

    test('preserves valid .pdf extension case-insensitively', () {
      expect(PdfWriter.sanitizeFileName('Report.PDF'), 'Report.PDF');
      expect(PdfWriter.sanitizeFileName('receipts'), 'receipts.pdf');
    });
  });

  group('PdfWriter.parseJpegHeader', () {
    test('extracts width, height, and components from SOF0 and SOF2', () {
      final rgb = buildSyntheticJpeg(width: 1200, height: 800, components: 3);
      final rgbInfo = PdfWriter.parseJpegHeader(rgb);
      expect(rgbInfo.width, 1200);
      expect(rgbInfo.height, 800);
      expect(rgbInfo.components, 3);

      final gray = buildSyntheticJpeg(
        width: 640,
        height: 480,
        components: 1,
        sofMarker: 0xC2,
      );
      final grayInfo = PdfWriter.parseJpegHeader(gray);
      expect(grayInfo.width, 640);
      expect(grayInfo.height, 480);
      expect(grayInfo.components, 1);
    });

    test('throws unsupportedFormat on non-JPEG bytes', () {
      expect(
        () => PdfWriter.parseJpegHeader(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47]),
        ),
        throwsA(
          isA<PageBindException>().having(
            (e) => e.code,
            'code',
            PageBindErrorCode.unsupportedFormat,
          ),
        ),
      );
    });
  });

  group('PdfWriter.writePdf', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('pagebind_pdf_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'writes valid multi-page PDF with DCTDecode and no /Info metadata',
      () async {
        final p1 = File('${tempDir.path}/p1.jpg');
        final p2 = File('${tempDir.path}/p2.jpg');
        await p1.writeAsBytes(
          buildSyntheticJpeg(width: 800, height: 1200, components: 3),
        );
        await p2.writeAsBytes(
          buildSyntheticJpeg(width: 1600, height: 900, components: 1),
        );

        final outPath = '${tempDir.path}/out.pdf';
        final progressEvents = <int>[];

        final result = await PdfWriter.writePdf(
          images: [
            PdfImageInput(jpegPath: p1.path, width: 800, height: 1200),
            PdfImageInput(jpegPath: p2.path, width: 1600, height: 900),
          ],
          outputPath: outPath,
          options: const PdfOptions(
            pageSize: PageSize.a4,
            orientation: PageOrientation.auto,
            margin: 24,
            fit: PageFit.contain,
          ),
          onPageWritten: (done, total) => progressEvents.add(done),
        );

        expect(result.pageCount, 2);
        expect(result.sizeBytes, greaterThan(0));
        expect(progressEvents, [1, 2]);
        expect(await File('$outPath.tmp').exists(), isFalse);

        final pdfText = latin1.decode(await File(outPath).readAsBytes());
        expect(pdfText.startsWith('%PDF-1.4\n'), isTrue);
        expect(pdfText.trimRight().endsWith('%%EOF'), isTrue);
        expect(pdfText, contains('/Filter /DCTDecode'));
        expect(pdfText, contains('/DeviceRGB'));
        expect(pdfText, contains('/DeviceGray'));
        expect(pdfText, contains('/Count 2'));
        expect(pdfText, isNot(contains('/Info')));
        // Page 1 portrait A4, Page 2 landscape A4
        expect(pdfText, contains('/MediaBox [0 0 595.28 841.89]'));
        expect(pdfText, contains('/MediaBox [0 0 841.89 595.28]'));
      },
    );

    test('supports PageSize.fitImage and PageFit.cover clipping', () async {
      final p1 = File('${tempDir.path}/p1.jpg');
      await p1.writeAsBytes(buildSyntheticJpeg(width: 500, height: 300));
      final outPath = '${tempDir.path}/fit.pdf';

      await PdfWriter.writePdf(
        images: [PdfImageInput(jpegPath: p1.path, width: 500, height: 300)],
        outputPath: outPath,
        options: const PdfOptions(
          pageSize: PageSize.fitImage,
          margin: 10,
          fit: PageFit.cover,
        ),
      );

      final pdfText = latin1.decode(await File(outPath).readAsBytes());
      expect(pdfText, contains('/MediaBox [0 0 520 320]'));
      expect(pdfText, contains('10 10 500 300 re W n'));
    });

    test('throws emptySession when images list is empty', () async {
      expect(
        () => PdfWriter.writePdf(
          images: const [],
          outputPath: '${tempDir.path}/empty.pdf',
          options: const PdfOptions(),
        ),
        throwsA(
          isA<PageBindException>().having(
            (e) => e.code,
            'code',
            PageBindErrorCode.emptySession,
          ),
        ),
      );
    });

    test('cancellation leaves no output or temp file', () async {
      final p1 = File('${tempDir.path}/p1.jpg');
      await p1.writeAsBytes(buildSyntheticJpeg(width: 400, height: 400));
      final outPath = '${tempDir.path}/cancelled.pdf';

      await expectLater(
        () => PdfWriter.writePdf(
          images: [PdfImageInput(jpegPath: p1.path, width: 400, height: 400)],
          outputPath: outPath,
          options: const PdfOptions(),
          isCancelled: () => true,
        ),
        throwsA(
          isA<PageBindException>().having(
            (e) => e.code,
            'code',
            PageBindErrorCode.cancelled,
          ),
        ),
      );

      expect(await File(outPath).exists(), isFalse);
      expect(await File('$outPath.tmp').exists(), isFalse);
    });
  });
}
