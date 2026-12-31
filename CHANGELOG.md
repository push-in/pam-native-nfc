# Changelog

## 0.2.4 - 2026-12-31

- `availability()` completes when the platform call fails. The PHP side used to decode the
  failure message as a wire map, so the callback never ran and the app got a "Wire payload is
  truncated." error instead. A failure now completes with `Unavailable`.

## 0.2.3 - 2026-12-12

- iOS: `beginRead()` delivers `TagDiscovered`. The module implemented both
  `readerSession(_:didDetectNDEFs:)` and `readerSession(_:didDetect:)`, and CoreNFC calls only
  the second when both exist, so every read ended in `Error` ("Tag is read-only or has
  insufficient capacity."). Reads now go through `didDetect` with `readNDEF`, as writes do; a
  formatted tag that holds no message reads as no records, as on Android, and a tag without NDEF
  support reports "Tag does not support NDEF.".
- iOS: a session's late callbacks no longer act on the next one. The result of a tag operation
  that finishes after `cancel()` or a new `beginRead()`/`write()` is dropped, and the end of a
  replaced session no longer clears the new one (a later `cancel()` then left the sheet open).
- iOS: the Swift module compiles for iOS 15.0 and its session flow runs under XCTest on a
  simulator in CI (`tests/ios/run.sh`), with test doubles for the CoreNFC session and tag.

## 0.2.2 - 2026-12-09

- Security: the README writes `https://example.com` to the NFC tag instead of `pam.dev`, a domain
  the project does not own and anyone could register; users copied that URI onto tags. The
  package contracts fail when a tracked file outside the changelogs names that domain again, and
  a failing contract now exits non-zero (it printed FAIL and exited 0).

## 0.2.1 - 2026-12-08

- Installs with PAM Native 1.x: `pushinbr/pam-native` accepts `^0.8 || ^0.9 || ^0.10 || ^1.0`,
  and the plugin manifest accepts cores below 2.0.0. No code change since 0.2.0.

## 0.2.0 - 2026-08-23

- Supports PAM Native 0.8 on PHP 8.5.

## 0.1.0 - 2026-08-01

- Initial public release of the documented PAM Native package contract.
- Add bounded input validation, sequential integer protocol enums, automated
  package tests, and PHP 8.4/8.5 continuous integration.

