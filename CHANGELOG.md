## 0.9.2

- Updated `homepage` and `repository` URLs in `pubspec.yaml` and `ios/pagebind.podspec` to `https://github.com/developer-celusion/pagebind`.

## 0.9.1

- Updated `README.md` documentation.

## 0.9.0

- Initial pre-1.0 release of `pagebind`:
  - Session-based headless API (`PageBind`, `PageBindSession`, `PageItem`, `PdfTask`).
  - System camera capture, photo picker, and document picker on Android and iOS without storage permissions.
  - Native image decoding, downsampling, EXIF orientation baking, metadata stripping, and JPEG compression presets (`small`, `balanced`, `high`, `original`, `custom`).
  - Pure-Dart streaming PDF 1.4 writer in a background isolate with progress and cancellation.
  - System "Save As" export (`PageBind.saveAs`), Android lost-capture recovery (`hasLostData` / `recoverLostData`), and automatic stale session cleanup.
