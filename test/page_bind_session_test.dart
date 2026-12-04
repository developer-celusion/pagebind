import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pagebind/pagebind.dart';
import 'package:pagebind/src/channel.dart';

import 'pdf_writer_test.dart';

class _FakePageBindPlatform implements PageBindPlatform {
  _FakePageBindPlatform(this.sessionDir);

  final Directory sessionDir;
  int nextId = 1;
  bool lostDataAvailable = false;
  bool disposed = false;
  bool cleared = false;
  final List<String> removedIds = [];
  String? lastSavedFileName;

  List<NativePageItem> nextCameraResult = [];
  NativeAddResult nextPickImagesResult = const NativeAddResult(
    added: [],
    rejected: [],
  );
  NativeAddResult nextPickFilesResult = const NativeAddResult(
    added: [],
    rejected: [],
  );
  List<NativePageItem> nextRecoveredResult = [];

  final Map<String, Compression> preparedCompressions = {};
  final Map<String, int> preparedRotations = {};

  @override
  Future<NativeSessionInfo> createSession({
    required int maxInputBytesPerFile,
    required int maxPixelDimension,
    required int staleSessionMaxAgeMs,
  }) async {
    return NativeSessionInfo(sessionId: 'sess-1', sessionDir: sessionDir.path);
  }

  @override
  Future<List<NativePageItem>> captureFromCamera({
    required String sessionId,
  }) async {
    return nextCameraResult;
  }

  @override
  Future<NativeAddResult> pickImages({
    required String sessionId,
    int? limit,
  }) async {
    return nextPickImagesResult;
  }

  @override
  Future<NativeAddResult> pickFiles({
    required String sessionId,
    int? limit,
  }) async {
    return nextPickFilesResult;
  }

  @override
  Future<bool> hasLostData() async => lostDataAvailable;

  @override
  Future<List<NativePageItem>> recoverLostData({
    required String sessionId,
  }) async {
    lostDataAvailable = false;
    return nextRecoveredResult;
  }

  @override
  Future<NativePreparedImage> prepareImageForPdf({
    required String sessionId,
    required String itemId,
    required int rotationQuarterTurns,
    required Compression compression,
  }) async {
    preparedCompressions[itemId] = compression;
    preparedRotations[itemId] = rotationQuarterTurns;

    final file = File('${sessionDir.path}/prep_$itemId.jpg');
    final w = rotationQuarterTurns.isOdd ? 600 : 800;
    final h = rotationQuarterTurns.isOdd ? 800 : 600;
    await file.writeAsBytes(
      buildSyntheticJpeg(
        width: w,
        height: h,
        components: compression.grayscale ? 1 : 3,
      ),
    );
    return NativePreparedImage(
      jpegPath: file.path,
      width: w,
      height: h,
      sizeBytes: await file.length(),
    );
  }

  @override
  Future<void> removeItem({
    required String sessionId,
    required String itemId,
  }) async {
    removedIds.add(itemId);
  }

  @override
  Future<void> clearSession({required String sessionId}) async {
    cleared = true;
  }

  @override
  Future<void> disposeSession({required String sessionId}) async {
    disposed = true;
  }

  @override
  Future<int> purgeStaleSessions({required int maxAgeMs}) async => 2;

  @override
  Future<bool> saveAs({
    required String pdfPath,
    required String fileName,
  }) async {
    lastSavedFileName = fileName;
    return true;
  }

  NativePageItem makeItem({
    String? id,
    PageSource source = PageSource.photoPicker,
    int width = 800,
    int height = 600,
  }) {
    final itemId = id ?? 'item-${nextId++}';
    return NativePageItem(
      id: itemId,
      source: source,
      displayName: '$itemId.jpg',
      thumbnailPath: '${sessionDir.path}/thumb_$itemId.jpg',
      width: width,
      height: height,
      originalBytes: 500000,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late _FakePageBindPlatform fake;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pagebind_sess_test_');
    fake = _FakePageBindPlatform(tempDir);
    PageBind.debugPlatformOverride = fake;
  });

  tearDown(() async {
    PageBind.debugPlatformOverride = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'session item management: add, move, rotate, compression override, remove, clear',
    () async {
      final session = await PageBind.createSession(
        config: const PageBindConfig(maxItems: 5),
      );
      final emissions = <int>[];
      final sub = session.changes.listen(
        (items) => emissions.add(items.length),
      );

      fake.nextCameraResult = [
        fake.makeItem(id: 'a', source: PageSource.camera),
      ];
      final cam = await session.captureFromCamera();
      expect(cam.length, 1);
      expect(session.items.first.id, 'a');

      // Cancel camera returns empty list
      fake.nextCameraResult = [];
      expect(await session.captureFromCamera(), isEmpty);

      // Pick images with 1 accepted and 1 rejected
      fake.nextPickImagesResult = NativeAddResult(
        added: [fake.makeItem(id: 'b', width: 1000, height: 500)],
        rejected: const [
          RejectedItem(
            displayName: 'bad.gif',
            reason: 'Unsupported',
            code: PageBindErrorCode.unsupportedFormat,
          ),
        ],
      );
      final pickRes = await session.pickImages(limit: 5);
      expect(pickRes.added.length, 1);
      expect(pickRes.rejected.length, 1);

      // Move b before a
      session.move(from: 1, to: 0);
      expect(session.items.map((e) => e.id).toList(), ['b', 'a']);

      // Rotate b by 1 quarter turn -> swaps width & height
      session.rotate('b', quarterTurns: 1);
      expect(session.items.first.rotation, 1);
      expect(session.items.first.width, 500);
      expect(session.items.first.height, 1000);

      // Per-item compression override
      const small = Compression.small(grayscale: true);
      session.setCompression('b', small);
      expect(session.items.first.compressionOverride, small);
      session.setCompression('b', null);
      expect(session.items.first.compressionOverride, isNull);

      // Remove and clear
      await session.remove('a');
      expect(fake.removedIds, ['a']);
      expect(session.items.length, 1);

      await session.clear();
      expect(fake.cleared, isTrue);
      expect(session.items, isEmpty);

      await sub.cancel();
      expect(emissions, isNotEmpty);

      await session.dispose();
      expect(fake.disposed, isTrue);
      expect(
        () => session.captureFromCamera(),
        throwsA(
          isA<PageBindException>().having(
            (e) => e.code,
            'code',
            PageBindErrorCode.sessionDisposed,
          ),
        ),
      );
    },
  );

  test(
    'createPdf throws emptySession when empty and creates PDF in isolate when populated',
    () async {
      final session = await PageBind.createSession();
      expect(
        () => session.createPdf(),
        throwsA(
          isA<PageBindException>().having(
            (e) => e.code,
            'code',
            PageBindErrorCode.emptySession,
          ),
        ),
      );

      fake.nextPickFilesResult = NativeAddResult(
        added: [
          fake.makeItem(id: 'p1', source: PageSource.documentPicker),
          fake.makeItem(id: 'p2', source: PageSource.documentPicker),
        ],
        rejected: const [],
      );
      await session.pickFiles();
      session.rotate('p1', quarterTurns: 1);
      session.setCompression('p2', const Compression.small(grayscale: true));

      final task = session.createPdf(
        options: const PdfOptions(fileName: '../../evil/report'),
      );
      final progress = <int>[];
      final pSub = task.progress.listen((p) => progress.add(p.done));

      final pdf = await task.result;
      await pSub.cancel();

      expect(pdf.pageCount, 2);
      expect(pdf.path.endsWith('/report.pdf'), isTrue);
      expect(await File(pdf.path).exists(), isTrue);
      expect(progress, [1, 2]);
      expect(fake.preparedRotations['p1'], 1);
      expect(fake.preparedCompressions['p2']?.grayscale, isTrue);

      await PageBind.saveAs(pdf);
      expect(fake.lastSavedFileName, 'report.pdf');

      await session.dispose();
    },
  );

  test('lost data recovery and stale session purge', () async {
    fake.lostDataAvailable = true;
    fake.nextRecoveredResult = [
      fake.makeItem(id: 'rec-1', source: PageSource.recovered),
    ];

    expect(await PageBind.hasLostData(), isTrue);
    final session = await PageBind.createSession();
    final recovered = await session.recoverLostData();
    expect(recovered.length, 1);
    expect(session.items.single.source, PageSource.recovered);
    expect(await PageBind.hasLostData(), isFalse);
    expect(await PageBind.purgeStaleSessions(), 2);

    await session.dispose();
  });

  test(
    'MethodChannelPageBind maps PlatformException to PageBindException',
    () async {
      const channel = MethodChannel('dev.pagebind.pagebind/methods_test');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            throw PlatformException(
              code: 'permissionDenied',
              message: 'Denied',
            );
          });

      final mc = MethodChannelPageBind(channel);
      await expectLater(
        () => mc.captureFromCamera(sessionId: 's1'),
        throwsA(
          isA<PageBindException>().having(
            (e) => e.code,
            'code',
            PageBindErrorCode.permissionDenied,
          ),
        ),
      );
    },
  );
}
