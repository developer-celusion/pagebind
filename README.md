# pagebind

A headless Flutter plugin for Android and iOS that captures or picks images from the system camera, photo picker, or document picker, compresses them natively, and binds them into a single PDF in a background Dart isolate.

## Features

- **Headless by design**: Ships zero widgets; your app owns every screen.
- **Zero third-party Dart dependencies**: Pure-Dart streaming PDF 1.4 writer (`DCTDecode` JPEG embedding, no double lossy pass).
- **No storage or photo library permissions**: Uses Android Photo Picker / `ACTION_OPEN_DOCUMENT` / `ACTION_CREATE_DOCUMENT` and iOS `PHPickerViewController` / `UIDocumentPickerViewController`.
- **Configurable compression**: `small`, `balanced` (default), `high`, `original`, and `custom` (with optional grayscale), plus per-item overrides.
- **Session lifecycle & privacy**: App-private cache directory, EXIF/GPS stripping, automatic 24-hour stale session purge, and Android camera process-death recovery (`hasLostData()` / `recoverLostData()`).

## Platform setup

- **Android**: Minimum SDK 24. HEIC/HEIF decoding is supported on API 28+ (`unsupportedFormat` below API 28). No permissions are declared by the plugin.
- **iOS**: Minimum iOS 14.0 (supports both Swift Package Manager and CocoaPods). Add `NSCameraUsageDescription` to your app's `Info.plist` if you use `captureFromCamera()`.

## Quick start

```dart
final session = await PageBind.createSession(
  config: const PageBindConfig(
    compression: Compression.balanced(),
    maxItems: 30,
  ),
);

await session.captureFromCamera();
await session.pickImages(limit: 10);
await session.pickFiles();

session.move(from: 1, to: 0);
session.rotate(session.items.first.id, quarterTurns: 1);

final task = session.createPdf(
  options: const PdfOptions(
    pageSize: PageSize.a4,
    orientation: PageOrientation.auto,
    margin: 24,
    fit: PageFit.contain,
    fileName: 'document.pdf',
  ),
);

task.progress.listen((p) => debugPrint('${p.done}/${p.total}'));
final pdf = await task.result;

await PageBind.saveAs(pdf);
await session.dispose();
```
