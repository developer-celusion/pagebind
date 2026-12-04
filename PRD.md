# PRD: Flutter Capture-to-PDF Plugin

Dec 4, 2026 · @Antarix Tandon

## Name

Use **`pagebind`**: it says what the plugin does (binds pages into one document), is short, and doesn't tie you to the camera or to one UI.

| Candidate | Why it works | Drawback |
| --- | --- | --- |
| `pagebind` (recommended) | Covers camera, gallery and files | "PDF" is not in the name, so add it to the description and pub.dev topics |
| `snapbind` | Evokes capture then combine | Sounds camera-only |
| `paperbind` | Friendly and document-like | Less obviously a developer tool |
| `pdf_composer` | Easy to find by search | Generic and hard to brand |

A web search showed no Flutter package called `pagebind`, but that is not a registry or trademark check. Confirm on pub.dev before creating the repository.

## Overview and goals

`pagebind` is a headless Flutter plugin for Android and iOS. It collects images from the camera, photo picker or document picker, compresses them, and produces one PDF.

**Problem.** Developers often combine separate packages for capture, picking, compression and PDF writing. That adds dependencies, permissions, fixed UI and temporary files nobody cleans up.

**What "pure Dart and Flutter" means here.** Dart alone cannot open a camera or system picker. This PRD therefore assumes:

- No third-party pub.dev packages, and no third-party or AndroidX native libraries.
- Public API, session logic and PDF writing in Dart.
- A thin Kotlin and Swift layer, using only OS frameworks, for capture, picking, image decoding and JPEG encoding.

**Goals**

1. Capture or pick many items and produce one PDF in a few API calls.
2. Let the host app own every screen it can; the plugin ships no widgets.
3. Make compression configurable, with sensible presets.
4. Require no storage or photo library permission.
5. Keep user files private and delete temporary copies predictably.

**Non-goals for 1.0**

- Edge detection, perspective correction, filters or OCR.
- A custom in-app camera preview.
- Converting DOCX, XLSX, PPTX or other office files.
- Editing, signing or password-protecting PDFs.
- Web and desktop platforms.

## Users and flows

The direct user is a Flutter developer; the end user is someone using that developer's app.

| Use case | Example |
| --- | --- |
| KYC and onboarding | Photograph an ID front and back, submit one PDF under an upload limit |
| Expenses | Combine several receipt photos |
| Education | Submit handwritten pages as one assignment |
| Insurance and field work | Mix new photos with existing gallery images |

**Core flow**

1. The app creates a session.
2. The user adds items from the camera, photo picker or document picker, in any mix.
3. The app draws its own list using each item's thumbnail and metadata.
4. The user reorders, rotates or removes items.
5. The app calls `createPdf` and shows progress, with a cancel option.
6. The app previews, uploads or saves the PDF through the system save dialog.
7. The app disposes the session, which deletes temporary files.

Cancelling a camera or picker is a normal result (an empty list), not an error.

## Functional requirements

P0 ships in 1.0, P1 in 1.1.

| ID | Requirement | Acceptance criteria | Priority |
| --- | --- | --- | --- |
| F1 | Camera capture | Opens the system camera; returns one item per call; repeat calls add pages | P0 |
| F2 | Photo picking | Multi-select with a configurable maximum; keeps picker order where the OS provides it | P0 |
| F3 | Document picking | Multi-select JPEG, PNG, WebP and HEIC/HEIF from system and cloud providers | P0 |
| F4 | Item management | Add, remove, reorder, rotate by 90°, clear | P0 |
| F5 | Thumbnails and metadata | Thumbnail path, display name, dimensions, original and estimated size | P0 |
| F6 | Compression | Presets plus custom values; session default with per-item override | P0 |
| F7 | PDF creation | One image per page; page size, orientation, margin, fit mode | P0 |
| F8 | Progress and cancel | Per-item progress stream; cancel leaves no partial file | P0 |
| F9 | Save a copy | System "save as" dialog, no permission | P0 |
| F10 | Lost result recovery | Recovers a capture if Android kills the app while the camera is open | P0 |
| F11 | Cleanup | Explicit dispose plus purge of stale sessions on next start | P0 |
| F12 | Size target | Optional maximum PDF size; reports when it cannot be met | P1 |
| F13 | PDF as input | Pages are rendered to images and added to the session; selectable text is lost | P1 |

Unsupported or corrupt files are rejected one by one with a reason. The rest of a multi-selection still imports.

## Public Dart API

The API is session-based and returns plain data, so any state management or UI works with it. Names below are proposed.

```dart
final session = await PageBind.createSession(
  config: const PageBindConfig(
    compression: Compression.balanced(),
    maxItems: 30,
    maxInputBytesPerFile: 25 * 1024 * 1024,
  ),
);

await session.captureFromCamera();          // List<PageItem>
await session.pickImages(limit: 10);        // AddResult
await session.pickFiles();                  // AddResult

session.items;                              // List<PageItem>
session.changes;                            // Stream<List<PageItem>>
session.move(from: 2, to: 0);
session.rotate(itemId, quarterTurns: 1);
await session.remove(itemId);

final task = session.createPdf(
  options: const PdfOptions(
    pageSize: PageSize.a4,
    orientation: PageOrientation.auto,
    margin: 24,                             // PDF points
    fit: PageFit.contain,
    fileName: 'claim.pdf',
  ),
);
task.progress.listen((p) => print('${p.done}/${p.total}'));
final PdfResult pdf = await task.result;    // path, bytes, pageCount
// task.cancel();

await PageBind.saveAs(pdf);                 // system save dialog
await session.dispose();                    // deletes temp files and the PDF
```

| Type | Key fields |
| --- | --- |
| `PageItem` | `id`, `source`, `displayName`, `thumbnailPath`, `width`, `height`, `originalBytes`, `estimatedBytes`, `rotation` |
| `AddResult` | `added`, `rejected` (name and reason) |
| `PdfResult` | `path`, `sizeBytes`, `pageCount`, `targetMet` |
| `PageBindException` | `code`, `message` (no file paths) |

`recoverLostData()` returns anything captured before an Android process restart.

## Compression and PDF generation

Every image is resized and re-encoded as JPEG natively, and those bytes are embedded in the PDF unchanged by a small Dart writer.

| Preset | Longest edge (px) | JPEG quality | Intended use |
| --- | --- | --- | --- |
| `small` | 1240 | 60 | Strict upload limits |
| `balanced` (default) | 1754 (about 150 DPI on A4) | 75 | General documents |
| `high` | 2480 | 85 | Small print |
| `original` | No resize | 92 | Quality first |
| `custom` | Any | 1–100 | Host decides; optional grayscale |

These values are starting points to tune against a test set of receipts, IDs and handwriting.

**Image rules**

- Never upscale.
- Apply EXIF orientation to pixels, then drop all metadata, including GPS.
- Downsample while decoding, so large photos are not fully loaded.
- Flatten transparency onto white.
- Process one full-size image at a time.

**Size target (P1).** Lower quality in steps down to a floor (default 40), then reduce dimensions. If the target is still missed, return the PDF with `targetMet = false`.

**PDF writer**

- Embeds JPEG streams with the `DCTDecode` filter, avoiding a second lossy pass.
- Writes pages to disk as it goes, in a background isolate.
- Writes to a temporary name and renames on success.
- Adds no author, device or location metadata.

The native PDF APIs are not used for writing because they give less direct control over how images are encoded, and so over file size.

## Architecture and platforms

&#91;embedded content: architecture · host app, Dart layer, two native layers\]

Only file paths and settings cross the channel, never image bytes.

| Area | Decision |
| --- | --- |
| Minimum versions | Flutter 3.44, Dart 3.12, Android API 24, iOS 14 |
| iOS packaging | Ship both Swift Package Manager and CocoaPods support, [as Flutter advises](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-plugin-authors) |
| Android build | [Built-in Kotlin](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin/for-plugin-authors), compatible with AGP 9 |
| Android photo picker | `ACTION_PICK_IMAGES` on API 33+ or [Android 11+ with the SDK extension](https://developer.android.com/guide/sdk-extensions); otherwise `ACTION_OPEN_DOCUMENT` filtered to images |
| HEIC on Android | Decode on API 28+; reject with `unsupportedFormat` below that |
| Activity results | Flutter's activity binding, so no AndroidX Activity dependency |
| Channels | Hand-written, typed wrappers; one active picker or camera request at a time |

## Permissions, security and privacy

The plugin declares no permissions of its own. iOS still requires camera consent.

| Action | Android | iOS |
| --- | --- | --- |
| Camera | None, unless the host app declares `CAMERA` | `NSCameraUsageDescription` and the system prompt |
| Photo picking | None | None (`PHPicker`) |
| Document picking | None | None |
| Save a copy | None (`ACTION_CREATE_DOCUMENT`) | None (export picker) |

**Android camera caveat.** If the host app declares `CAMERA` and it is not granted, launching the system camera [throws a `SecurityException`](https://developer.android.com/privacy-and-security/minimize-permission-requests.md.txt). The plugin must detect this case, request the permission, and return `permissionDenied` if refused.

**Secure file handling**

- Copy every input into an app-private, per-session cache folder with a random name.
- Never modify or delete the user's original.
- Share the camera output file only through a non-exported provider with a temporary URI grant.
- Check file type by content, not extension.
- Enforce limits on item count, bytes and pixel dimensions.
- Sanitise output file names to block path traversal.
- Apply iOS Data Protection to session files and keep them out of backups.
- Delete raw copies once compressed; delete the session on dispose.
- Purge sessions older than 24 hours (configurable) at startup.
- Make no network calls, collect no analytics, and log no names or paths.
- Include an iOS privacy manifest that matches the APIs actually used.

**Limits to document.** Deletion is not forensic erasure. The PDF is not encrypted. Once the host app saves or uploads it, protection is the host's job.

## Quality, errors and testing

Performance figures are proposed targets, to be confirmed on a mid-range device.

| Measure | Target for 1.0 |
| --- | --- |
| 20 photos of 12 MP to PDF, `balanced` | Under 15 seconds |
| Same job, file size | Under 8 MB |
| Extra peak memory | Under 200 MB |
| UI responsiveness | No main-thread decoding or encoding |
| Third-party dependencies | Zero |
| Dart test coverage | At least 85% |

| Error code | When |
| --- | --- |
| `permissionDenied` | Camera access refused |
| `cameraUnavailable` | No camera or camera app |
| `requestInProgress` | A picker or camera is already open |
| `unsupportedFormat` | File type cannot be decoded |
| `fileTooLarge` | Byte or pixel limit exceeded |
| `readFailed` | Cloud or provider file cannot be read |
| `insufficientStorage` | Not enough space for output |
| `cancelled` | PDF task cancelled |
| `sessionDisposed` | Call made after dispose |

**Testing**

- Dart unit tests for session rules and PDF structure.
- Native tests for orientation, resizing and metadata removal.
- Open output PDFs in several common viewers.
- Device matrix: Android API 24, 28, 30, 33 and latest; iOS 14 (or the oldest testable) and latest.
- Failure cases: rotation, process death, low storage, offline cloud files, corrupt input.

**Release checklist:** README, API docs, an example app with its own custom UI, changelog, license and a security reporting policy.

## Milestones, risks and open questions

The estimate is about 8 weeks to 1.0 for one developer comfortable with Dart, Kotlin and Swift.

| Milestone | Weeks | Exit criteria |
| --- | --- | --- |
| M1 Foundations | 1 | API frozen as draft; plugin builds on both platforms |
| M2 Acquisition | 2–3 | Camera, photo and document picking work without storage permission |
| M3 Compression and PDF | 4–5 | Presets, PDF writer, progress and cancel |
| M4 Security and resilience | 6 | Cleanup, limits, lost-result recovery |
| M5 Release 1.0 | 7–8 | Device testing, docs, example app, publish |
| M6 Release 1.1 | After 1.0 | Size target and PDF input |

| Risk | Mitigation |
| --- | --- |
| Camera apps behave differently across Android vendors | Test real devices; handle missing or empty results |
| Writing a provider instead of using AndroidX adds security surface | Keep it minimal; dedicated review and tests |
| Memory pressure on large images | Downsample on decode; process serially |
| Hand-written PDF output rejected by some viewers | Follow the PDF specification; validate in CI |
| Toolchain changes in Flutter, AGP or Xcode | Build the example app against stable and beta |

**Open questions**

- [ ] Is a thin native layer acceptable under your "pure Dart and Flutter" rule?
- [ ] Are system camera screens enough, or must the host build its own viewfinder? A custom one needs camera permission and much more work.
- [ ] Does "files" include existing PDFs in 1.0? This draft puts them in 1.1.
- [ ] Is password protection needed? It is out of scope here.
- [ ] Which license: MIT, BSD-3 or Apache-2.0?

**Sources:** [Android permission guidance](https://developer.android.com/privacy-and-security/minimize-permission-requests.md.txt) · [Android SDK extensions](https://developer.android.com/guide/sdk-extensions) · [Flutter Swift Package Manager guide](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-plugin-authors) · [Flutter built-in Kotlin guide](https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin/for-plugin-authors)
