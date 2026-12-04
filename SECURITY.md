# Security Policy

## Reporting a Vulnerability

If you discover a security issue in `pagebind` (for example, path traversal, unintended file exposure, or metadata leakage), please report it privately to the maintainers before opening a public issue.

## Security Design Notes

- Session files are stored in app-private cache directories with randomized session and item identifiers.
- Camera capture on Android shares only a single temporary file via a non-exported `FileProvider` restricted to `pagebind_sessions/`.
- Output file names are sanitized to strip directory separators, traversal sequences, and control characters.
- Input files are validated by magic bytes, byte-size limits, and pixel-dimension limits.
- EXIF, GPS, and PDF `/Info` metadata are stripped from generated outputs.
- Error messages and logs never include local file paths.
