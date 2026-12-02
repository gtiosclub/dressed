# Verification, December 1–2, 2026

The signed simulator build passed all four `RemoteCatalogMatcherTests`. Seven backend unit tests, the local Firestore emulator authentication/quota checks, two Flask tests using the actual model, and three retrieval-tool tests passed. SwiftLint was unavailable locally.

The private worker rejected anonymous requests (403). A real deployed Firebase callable rejected an unauthenticated request (401), and a disposable synthetic Firebase account received the expected catalog reference match through the callable, worker and current Firestore filter in 1.4 seconds. The synthetic account was deleted afterward. See the JSON evidence alongside this file. The first worker request after startup took 39.73 seconds; cold-start latency remains a limitation.

The normally signed native app launched without mock-session flags and displayed the existing signed-in closet. MobileBuildMCP's semantic UI snapshot then stalled, so the complete photo-picker/review flow was **not verified interactively** for this change. Unit tests and the live API smoke are separate evidence, not a claim of full native UI acceptance.

The 21-image comparison uses catalog-source photos and known categories. It does not establish accuracy on independent user outfit photos or a calibrated no-match threshold.

Integration with current main exposed an app/share-extension bundle-ID mismatch (`com.jdayal.dresseddev` versus `gtiosclub.dressed.share`). Restored the app identifier to `gtiosclub.dressed`, matching Firebase configuration and the extension prefix. Both backend test suites pass (11 tests); all 42 recognition-helper tests pass.
