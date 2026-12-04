# pagebind

A headless Flutter plugin for Android and iOS that captures or picks images from the system camera, photo picker, or document picker, compresses them natively, and binds them into a single PDF in a background Dart isolate.

## Features

- **Headless by design**: Ships zero UI widgets; your app owns every screen.
- **Zero third-party Dart dependencies**: Pure-Dart streaming PDF 1.4 writer (`DCTDecode` JPEG embedding, avoiding a second lossy pass).
- **No storage or photo library permissions**: Uses Android Photo Picker / `ACTION_OPEN_DOCUMENT` / `ACTION_CREATE_DOCUMENT` and iOS `PHPickerViewController` / `UIDocumentPickerViewController`.
- **Configurable compression**: `small`, `balanced` (default), `high`, `original`, and `custom` (with optional grayscale), plus per-item overrides.
- **Privacy & cleanup**: App-private session cache, EXIF/GPS and PDF `/Info` metadata stripping, automatic 24-hour stale session purge, and Android camera process-death recovery (`hasLostData()` / `recoverLostData()`).

---

## Platform Setup

### Android

1. **Minimum SDK**: Ensure `minSdk` in your app's `android/app/build.gradle.kts` (or `build.gradle`) is at least `24`:

   ```kotlin
   android {
       defaultConfig {
           minSdk = 24
       }
   }
   ```

2. **Permissions**: `pagebind` declares **no** permissions in its manifest.
   - Photo picking uses the system Photo Picker (`ACTION_PICK_IMAGES`) on Android 13+ (and Android 11+ with R SDK extension >= 2), falling back to `ACTION_OPEN_DOCUMENT` on older versions.
   - Document picking uses `ACTION_OPEN_DOCUMENT`.
   - Saving a PDF copy uses `ACTION_CREATE_DOCUMENT`.
   - **Camera caveat**: If your host app's `AndroidManifest.xml` explicitly declares `<uses-permission android:name="android.permission.CAMERA" />`, Android requires runtime camera permission before launching the system camera intent. `pagebind` detects this automatically, requests `CAMERA` at runtime, and throws `PageBindErrorCode.permissionDenied` if refused. If your app does not declare `CAMERA`, no permission prompt is shown.

3. **FileProvider**: `pagebind` merges a non-exported `androidx.core.content.FileProvider` with authority `${applicationId}.pagebind.fileprovider` restricted to `cacheDir/pagebind_sessions/`. No manual manifest edits are required.

4. **HEIC / HEIF support**: Supported on Android 9 (API 28) and higher. On API 24–27, HEIC files are rejected with `PageBindErrorCode.unsupportedFormat`.

### iOS

1. **Minimum iOS version**: `14.0` (supports both Swift Package Manager and CocoaPods). If using CocoaPods, ensure your `ios/Podfile` targets iOS 14.0 or higher:

   ```ruby
   platform :ios, '14.0'
   ```

2. **Camera usage description**: If you call `captureFromCamera()`, add `NSCameraUsageDescription` to your app's `ios/Runner/Info.plist`:

   ```xml
   <key>NSCameraUsageDescription</key>
   <string>Used to capture document pages with the system camera.</string>
   ```

3. **Photo & document picking**: Uses `PHPickerViewController` and `UIDocumentPickerViewController`, so **no** `NSPhotoLibraryUsageDescription` is required.

4. **Privacy manifest**: `pagebind` bundles `PrivacyInfo.xcprivacy` declaring `NSPrivacyAccessedAPICategoryFileTimestamp` (`C617.1`) for stale session cache cleanup.

---

## Usage

### 1. Create a Session & Recover Lost Camera Captures

On Android, the OS may kill your app process while the system camera is open. Check `PageBind.hasLostData()` on startup and recover into your new session:

```dart
import 'package:pagebind/pagebind.dart';

Future<PageBindSession> initSession() async {
  final hasLost = await PageBind.hasLostData();

  final session = await PageBind.createSession(
    config: const PageBindConfig(
      compression: Compression.balanced(),
      maxItems: 30,
      maxInputBytesPerFile: 25 * 1024 * 1024, // 25 MB
      maxPixelDimension: 16000,
      staleSessionMaxAge: Duration(hours: 24),
    ),
  );

  if (hasLost) {
    final recovered = await session.recoverLostData();
    // Recovered items are already appended to session.items.
  }

  return session;
}
```

### 2. Capture or Pick Pages

Cancelling the camera or picker is a normal result (empty list / empty `AddResult`), not an exception.

```dart
// Capture a single photo with the system camera
final captured = await session.captureFromCamera();

// Pick multiple photos from the system photo picker
final photoResult = await session.pickImages(limit: 10);
for (final rejected in photoResult.rejected) {
  debugPrint('Skipped ${rejected.displayName}: ${rejected.reason}');
}

// Pick image files (JPEG, PNG, WebP, HEIC/HEIF) from system or cloud providers
final fileResult = await session.pickFiles(
  limit: 5,
  compression: const Compression.high(), // optional per-call override
);
```

### 3. Manage Pages & Per-Item Compression

Subscribe to `session.changes` (or read `session.items`) to render your own UI:

```dart
session.changes.listen((items) {
  // Rebuild your list/grid UI
});

// Reorder pages
session.move(from: 2, to: 0);

// Rotate clockwise by 90° steps (updates metadata & swaps width/height)
session.rotate(session.items.first.id, quarterTurns: 1);

// Override compression for a single page (e.g. grayscale receipt)
session.setCompression(
  session.items.first.id,
  const Compression.custom(
    maxLongestEdgePx: 1400,
    quality: 65,
    grayscale: true,
  ),
);

// Revert an item back to the session default compression
session.setCompression(session.items.first.id, null);

// Remove one item or clear all items
await session.remove(session.items.last.id);
await session.clear();
```

### 4. Compression Presets

| Preset | Longest edge (px) | JPEG quality | Intended use |
| --- | --- | --- | --- |
| `Compression.small()` | `1240` | `60` | Strict upload limits |
| `Compression.balanced()` (default) | `1754` (~150 DPI A4) | `75` | General documents |
| `Compression.high()` | `2480` | `85` | Small print |
| `Compression.original()` | No resize | `92` | Quality first |
| `Compression.custom(...)` | Any (`null` = no resize) | `1–100` | Custom + optional `grayscale` |

### 5. Create PDF, Track Progress, Cancel & Save As

```dart
final task = session.createPdf(
  options: const PdfOptions(
    pageSize: PageSize.a4, // a4, letter, legal, fitImage, or PageSize.custom(w, h)
    orientation: PageOrientation.auto, // auto, portrait, or landscape
    margin: 24, // PDF points (1 pt = 1/72 inch)
    fit: PageFit.contain, // contain, cover, or fill
    fileName: 'claim_bundle.pdf',
  ),
);

final sub = task.progress.listen((p) {
  debugPrint('Processing ${p.done}/${p.total}');
});

// Optional cancellation:
// await task.cancel();

try {
  final pdf = await task.result;
  debugPrint('PDF ready: ${pdf.pageCount} pages, ${pdf.sizeBytes} bytes');

  // Export via system Save As dialog (no storage permission required)
  final saved = await PageBind.saveAs(pdf);
  debugPrint('User saved PDF: $saved');
} on PageBindException catch (e) {
  debugPrint('Error [${e.code.name}]: ${e.message}');
} finally {
  await sub.cancel();
}

// Always dispose the session when done to delete all temporary files and PDFs
await session.dispose();
```

### 6. Error Handling

All operational errors throw `PageBindException` with a `PageBindErrorCode` and a privacy-safe message (never containing local file paths):

- `permissionDenied`: Camera access was refused.
- `cameraUnavailable`: No camera hardware or camera app available.
- `requestInProgress`: Another camera, picker, or save-as dialog is already active.
- `unsupportedFormat`: Unsupported or corrupt image format (or HEIC on Android < API 28).
- `fileTooLarge`: Byte-size, pixel-dimension, or `maxItems` limit exceeded.
- `readFailed`: File from a cloud or document provider could not be read.
- `insufficientStorage`: Not enough space to write the output PDF.
- `cancelled`: `PdfTask.cancel()` was called.
- `sessionDisposed`: Method called after `session.dispose()`.
- `emptySession`: `createPdf()` called with zero items.

---

## Automated Publishing (GitHub Actions)

This repository includes two workflows under `.github/workflows/`:

- `ci.yml`: Runs formatting, `flutter analyze`, `flutter test`, `dart doc`, and Android/iOS example builds on pushes and PRs to `main`.
- `publish.yml`: Publishes to `pub.dev` via OIDC (`id-token: write`) when a version tag matching `pubspec.yaml` (e.g. `v0.9.0`) is pushed, or via manual `workflow_dispatch` with a `dry_run` toggle. Configure automated publishing for your repository in your `pub.dev` package Admin settings before pushing a tag.
