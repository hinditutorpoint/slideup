# ROLE: Senior Android Security Engineer + OPPO App Market Compliance Auditor

Act as a senior Android security engineer, Flutter architect, reverse engineering specialist, and mobile application store compliance auditor.

## PROJECT DETAILS

- App Name: SlideUp
- GitHub Repository: https://github.com/hinditutorpoint/slideup
- Release Version: v1.0.20
- APK: https://github.com/hinditutorpoint/slideup/releases/download/v1.0.20/app-arm64-v8a-release.apk
- Platform: Flutter / Android
- Target Store: OPPO App Market
- Problem: OPPO repeatedly rejects the application without providing a clear rejection reason.
- Architecture: ARM64 (arm64-v8a)

## PRIMARY OBJECTIVE

Perform a complete, evidence-based Android APK and source-code compliance audit to identify every potential reason why OPPO App Market may reject SlideUp.

Do not make assumptions. Inspect the actual GitHub source code and download/analyze the actual APK. If a resource cannot be accessed, explicitly report the limitation rather than inventing findings.

## PHASE 1: SOURCE CODE AUDIT

Inspect the complete repository, including:

1. AndroidManifest.xml
2. build.gradle.kts and project-level Gradle files
3. MainActivity and Android native code
4. Flutter dependencies and pubspec.yaml
5. ProGuard / R8 configuration
6. Network security configuration
7. Privacy Policy HTML
8. Terms and Conditions
9. GitHub Actions and release workflows
10. Store listing and README descriptions

Identify:
- Unnecessary Android permissions.
- Dangerous permissions.
- Excessive storage access.
- Overlay and background execution permissions.
- Exported activities, services, receivers and providers.
- Unsafe intent filters.
- Insecure WebView configurations.
- Cleartext HTTP connections.
- Hardcoded API keys, passwords and secrets.
- Debug configurations accidentally included in release.
- Insecure file handling.
- Backup exposure of sensitive data.
- Third-party SDK privacy risks.

## PHASE 2: ACTUAL APK BINARY AUDIT

Download the exact v1.0.20 APK and inspect it using Android SDK tools, JADX, APKTool, apkanalyzer, aapt2 and other suitable static analysis tools.

Check:

1. APK signature and signing certificate.
2. APK Signature Schemes v1, v2, v3 and v4 where applicable.
3. Package name and version metadata.
4. Final merged Android Manifest.
5. Actual permissions requested.
6. minSdkVersion and targetSdkVersion.
7. Exported Android components.
8. Embedded native .so libraries.
9. Third-party SDKs and trackers.
10. Suspicious network endpoints.
11. Hardcoded secrets.
12. Debuggable and testOnly flags.
13. Backup and data extraction rules.
14. File provider and URI permissions.
15. APK integrity and compatibility.

Do not claim malware detection or security certification from static analysis alone.

## PHASE 3: FEATURE-LEVEL COMPLIANCE AUDIT

SlideUp includes:

- Video Player
- Audio Player
- Picture-in-Picture
- Floating Playback
- Video Editor
- FFmpeg Media Converter
- Live IPTV and M3U playlists
- PDF / EPUB / TXT Reader
- Private Browser
- Media Download
- Tracker Blocking
- Biometric Private Vault
- AI Image Generation
- Stock Media Integration
- File Manager

For each feature determine:

- Required permissions.
- Actual permission usage.
- Privacy implications.
- Copyright and content licensing implications.
- Whether the functionality is complete and production-ready.
- Potential OPPO policy violations.
- Whether the feature should be modified, restricted or removed.

Pay special attention to IPTV, third-party media downloading, browser ad suppression and copyright-protected content.

Do not automatically classify all IPTV or downloading functionality as illegal. Distinguish user-provided authorized content from unauthorized distribution.

## PHASE 4: PRIVACY AND DATA SECURITY

Compare the actual implementation against the Privacy Policy.

Verify:
- What data is collected.
- What data is transmitted.
- Third-party API integrations.
- Analytics and advertising SDKs.
- WebView cookies and browsing history.
- Local media access.
- Biometric vault encryption.
- Backup and restore behavior.
- User consent.
- Data deletion functionality.
- HTTPS and TLS configuration.

Identify every mismatch between actual implementation and privacy disclosures.

Recommend exact Privacy Policy updates based on verified behavior.

## PHASE 5: OPPO APP MARKET COMPLIANCE

Research current official OPPO App Market developer and application review requirements.

Check:
- App security requirements.
- Privacy policy requirements.
- Permission justification.
- Content and copyright requirements.
- APK signing requirements.
- SDK requirements.
- Application functionality requirements.
- Age rating and store listing accuracy.
- Background services and overlay restrictions.

Use current official documentation wherever available. Clearly distinguish official requirements from general Android best practices and potential reviewer concerns.

## PHASE 6: EXACT CODE FIXES

For every confirmed issue, provide:

1. Severity: Critical / High / Medium / Low.
2. Evidence: Actual file path and relevant code.
3. Why it may cause rejection.
4. Exact recommended correction.
5. Complete corrected code or configuration.
6. Potential impact on existing app functionality.
7. Verification steps.

Do not remove a permission simply because it looks dangerous. First identify its actual use throughout the project and determine whether an alternative Android API can preserve functionality.

Preserve all legitimate SlideUp features.

## PHASE 7: FINAL RELEASE STRATEGY

Prepare a production release checklist covering:

- Android Manifest cleanup.
- Permission minimization.
- Release signing.
- Privacy Policy.
- SDK compliance.
- Network security.
- APK integrity.
- Device compatibility.
- OPPO test-device validation.
- Store listing.
- Final submission verification.

## REQUIRED REPORT FORMAT

Create a detailed report with these sections:

1. Executive Summary.
2. Confirmed Issues.
3. Potential OPPO Rejection Reasons.
4. Critical Security Findings.
5. Permission-by-Permission Analysis.
6. Privacy Policy Mismatches.
7. Third-Party SDK Analysis.
8. Feature-Level Compliance.
9. Exact File-Wise Code Fixes.
10. Final OPPO Submission Checklist.

For every finding use:

| Field | Details |
|---|---|
| Severity | Critical / High / Medium / Low |
| Finding | Actual problem |
| Evidence | File path / code / APK evidence |
| Rejection Risk | Why OPPO may reject |
| Recommended Fix | Exact correction |
| Feature Impact | What could stop working |

## IMPORTANT INSTRUCTIONS

- Inspect the actual repository and APK, not just README documentation.
- Do not invent APK analysis results.
- Do not assume that every permission is prohibited.
- Do not recommend disabling legitimate features without technical justification.
- Do not claim that the app will definitely pass OPPO review.
- Distinguish confirmed defects from possible reviewer concerns.
- Identify inaccessible files and unavailable analysis tools.
- Prioritize changes that preserve app functionality while improving security and compliance.

The final objective is to produce a technically accurate, production-ready remediation plan for SlideUp v1.0.20 so that a corrected APK can be prepared for OPPO App Market resubmission.