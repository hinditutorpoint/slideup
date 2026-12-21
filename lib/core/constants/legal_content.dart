class LegalContent {
  LegalContent._();

  static const String appName = 'Slideup Media Player';
  static const String companyName = 'SlideUp Open Source Project';
  static const String companyEmail = 'hinditutorpoint@gmail.com';
  static const String grievanceOfficerEmail = 'hinditutorpoint@gmail.com';
  static const String companyWebsite =
      'https://hinditutorpoint.github.io/slideup/';
  static const String lastUpdated = 'December 21, 2026';

  static const String privacyPolicy =
      '''
Privacy Policy

Last Updated: $lastUpdated

$companyName ("we," "our," or "us") operates the $appName mobile application (the "App"). This Privacy Policy explains how we access, use, store, and safeguard information when you use the App.

CORE PRIVACY PRINCIPLE
$appName is primarily a local multimedia player, editor, and document reader. Your local media files (videos, audio, images, documents, and locked vault files) remain strictly on your device and are NOT uploaded or sold to external servers. The App does NOT include third-party advertising or analytics SDKs.

1. INFORMATION WE ACCESS & STORE LOCALLY

1.1 Device Storage & Local Media
• The App accesses local storage to discover, organize, play, edit, convert, and manage your media and document files strictly offline on your device.
• When you use the Biometric Vault, new locked files (.slock) are encrypted locally using authenticated AES-256-GCM encryption with PBKDF2-HMAC-SHA256 key derivation. Legacy SLOCK_V1 files remain supported for backward-compatible decryption.

1.2 App Settings & Local Databases
• Playback history, bookmarks, playlists, download records, and preferences are stored locally on your device using SQLite, Hive, and Android secure storage.
• Sensitive vault keys, SAF folder grants, databases, and temporary decrypted caches are excluded from Android cloud backup and device-to-device transfer rules.

1.3 Network Requests
• When you voluntarily use online features (such as IPTV playlists, Archive.org search, AdGuard filter updates, Pixabay stock media, optional AI model downloads, the optional AI Editing Planner, AI image generation, Google Cast, or the in-app private browser), requests are sent directly to the respective destination servers. We do not store your browsing history or media files on remote servers.

1.4 On-Device AI Processing
• Video Player AI tools (automatic subtitles, transcript search, silence detection, chapter detection, audio event detection, on-device speech denoising and text-to-speech readout) run locally on your device using downloaded model files. Your audio and video content is not uploaded to our servers.
• The optional AI Editing Planner and AI Image Generation features are the only AI features that transmit text prompts, and only when you configure a provider and use those features.

2. PERMISSIONS AND THEIR PURPOSES

• Storage / Media Access (READ_MEDIA_VIDEO, READ_MEDIA_AUDIO, READ_MEDIA_IMAGES, legacy READ/WRITE_EXTERNAL_STORAGE): To index, play, edit, and save local media and document files.
• All Files Access (MANAGE_EXTERNAL_STORAGE, optional): Used only for full local file management, vault operations, and direct backup/export on Android 11+ where Storage Access Framework (SAF) alone does not cover a user-selected directory.
• Camera (CAMERA, optional): Requested only when you explicitly choose to capture an image from the editor/picker.
• Internet & Network State (INTERNET, ACCESS_NETWORK_STATE): For streaming user-provided IPTV playlists, Archive.org, filter list updates, stock media, AI image generation, and browsing.
• Wi-Fi Multicast (CHANGE_WIFI_MULTICAST_STATE): For discovering Google Cast / mDNS receivers on your local network.
• Foreground Service (mediaPlayback / mediaProcessing): To keep audio playback, casting, and FFmpeg media conversion running reliably while backgrounded.
• Post Notifications (POST_NOTIFICATIONS): To display playback controls, conversion progress, and download status notifications.
• Biometric Authentication (USE_BIOMETRIC, legacy USE_FINGERPRINT on API 24-27): To unlock local Vault files. Biometric templates are handled strictly by Android OS and never stored by the App.
• Display Over Other Apps (SYSTEM_ALERT_WINDOW, optional): Requested only when you explicitly enable floating popup playback.

3. THIRD-PARTY SERVICES & INTEGRATIONS

The App connects to third-party services only when you use the corresponding feature:
• Internet Archive (Archive.org): Public catalog search and downloads (subject to Archive.org's terms and privacy policy).
• User-Provided IPTV / M3U Playlists & XTream Servers: Direct streaming from URLs you supply. Note: While HTTPS is enforced by default, legacy third-party stream servers you enter may require secure HTTPS URLs.
• AdGuard Filter Lists (raw.githubusercontent.com/AdguardTeam/AdguardFilters): Downloaded locally only to block advertising and tracking domains inside the private browser.
• Pixabay Stock Media API (optional, when configured): Search and preview of royalty-free stock media/music in the editor.
• AI Model Download Hosts (GitHub, Hugging Face, optional): On-device AI model files (speech recognition, speech enhancement, voice activity detection, punctuation, audio tagging, upscaling, background removal, text-to-speech) are downloaded only when you explicitly request them in Settings → AI Models. No personal data is sent in these requests.
• AI Editing Planner (optional, when configured): When you connect your own Gemini, OpenAI, or OpenAI-compatible API key, the text editing instruction you enter is sent to that provider so it can be converted into an edit plan. API keys are stored encrypted using Android secure storage and are never sent anywhere except the provider you configured.
• AI Image Generation APIs (optional, when configured): Text prompts you submit are transmitted to your selected AI provider (such as Stability AI, OpenAI, Replicate, DeepAI, Lexica, OpenRouter) or the developer-operated Cloudflare Worker endpoint (smplus.hinditutorpoint.workers.dev). We do not retain submitted prompts on our own servers.
• Google Cast: Local-network media casting powered by Google Play services Cast framework.
• Embedded WebView (Private Browser): Websites you visit operate under their own privacy policies. Private mode disables persistent caching and third-party cookies and enforces safe browsing and strict mixed-content blocking.

4. DATA SHARING & DISCLOSURE

We do not sell, rent, or trade personal data with advertisers or data brokers. No third-party analytics or crash-reporting SDKs are bundled in the App. We may disclose information only if required by law.

5. DATA SECURITY

• HTTPS is enforced by default for external network requests via Android Network Security Configuration.
• Local Vault credentials are stored using Android Keystore-backed secure storage.
• New .slock vault files use authenticated AES-256-GCM encryption with random salts and nonces.
• Sensitive databases and vault keys are excluded from Android backups and device transfers.

6. USER CONTROL & DATA DELETION

• Clear cache, playback history, and saved playlists anytime inside App Settings.
• Delete locked files or downloaded items directly from the File Manager or Vault.
• Uninstalling the App removes all locally stored app configurations, keys, and databases.

7. CHILDREN'S PRIVACY

The App is not directed to children under 13 years of age. We do not knowingly collect personal information from children under 13.

8. CHANGES TO THIS PRIVACY POLICY

We may update this Privacy Policy periodically by updating the "Last Updated" date and publishing the revised version both in-app and at $companyWebsite.

9. CONTACT & GRIEVANCE OFFICER

Developer Email: $companyEmail
Grievance Officer Email: $grievanceOfficerEmail
Website: $companyWebsite
Issue Tracker: https://github.com/hinditutorpoint/slideup/issues

10. CONSENT

By using $appName, you consent to this Privacy Policy.
''';

  static const String termsOfService =
      '''
Terms of Service

Last Updated: $lastUpdated

Please read these Terms of Service ("Terms") carefully before using the $appName mobile application (the "App") operated by $companyName ("we," "our," or "us").

By downloading, installing, or using the App, you agree to be bound by these Terms. If you do not agree to these Terms, do not use the App.

1. ACCEPTANCE OF TERMS

1.1 By accessing or using the App, you confirm that:
• You are at least 13 years of age
• You have the legal capacity to enter into these Terms
• You will comply with these Terms and all applicable laws

1.2 We reserve the right to modify these Terms at any time. Continued use of the App after changes constitutes acceptance of the modified Terms.

2. DESCRIPTION OF SERVICE

2.1 The App provides:
• Search functionality for content on Archive.org
• Ability to browse PDF documents, videos, and audio files
• Download capability for personal, non-commercial use
• Favorites/bookmarking features
• Offline access to downloaded content

2.2 The App is a third-party client that accesses publicly available content from the Internet Archive (Archive.org). We are not affiliated with or endorsed by Archive.org.

3. USER RESPONSIBILITIES

3.1 You agree to:
• Use the App only for lawful purposes
• Respect intellectual property rights of content creators
• Not use the App to distribute illegal content
• Not attempt to circumvent any security measures
• Not use automated systems to access the App
• Not interfere with the App's functionality

3.2 You are solely responsible for:
• Your use of downloaded content
• Ensuring compliance with copyright laws
• Any consequences arising from your use of the App

4. INTELLECTUAL PROPERTY

4.1 App Ownership
The App, including its design, features, and code, is owned by $companyName and protected by intellectual property laws.

4.2 Content Ownership
• Content accessed through the App belongs to respective copyright holders
• Archive.org content is subject to various licenses (Public Domain, Creative Commons, etc.)
• You must respect the license terms of each piece of content

4.3 Your License
We grant you a limited, non-exclusive, non-transferable, revocable license to use the App for personal, non-commercial purposes.

5. CONTENT AND COPYRIGHT

5.1 Third-Party Content
• All content (PDFs, videos, audio) is hosted by Archive.org
• We do not host, store, or control this content
• Content availability depends on Archive.org

5.2 Copyright Compliance
• We respect intellectual property rights
• We comply with the Digital Millennium Copyright Act (DMCA)
• If you believe content infringes your copyright, contact Archive.org directly

5.3 Fair Use
Downloads should be for:
• Personal research and education
• Private study
• Other fair use purposes as defined by law

6. DOWNLOADS AND STORAGE

6.1 Download Rights
• You may download content for personal, non-commercial use
• Downloaded content is subject to original license terms
• You may not redistribute downloaded content commercially

6.2 Storage
• Downloaded files are stored on your device
• You are responsible for managing your storage
• We are not responsible for data loss

7. DISCLAIMERS

7.1 "AS IS" Basis
THE APP IS PROVIDED "AS IS" AND "AS AVAILABLE" WITHOUT WARRANTIES OF ANY KIND, EXPRESS OR IMPLIED.

7.2 No Guarantees
We do not guarantee that:
• The App will be uninterrupted or error-free
• Content will always be available
• Downloads will always succeed
• The App will meet your specific requirements

7.3 Content Accuracy
We are not responsible for:
• Accuracy of content metadata
• Quality of content files
• Completeness of search results

8. LIMITATION OF LIABILITY

8.1 TO THE MAXIMUM EXTENT PERMITTED BY LAW:
• We shall not be liable for any indirect, incidental, special, consequential, or punitive damages
• Our total liability shall not exceed the amount you paid for the App (if any)
• We are not liable for any damages arising from third-party content

8.2 This limitation applies to:
• Loss of data or content
• Device damage or malfunction
• Business interruption
• Any other damages or losses

9. INDEMNIFICATION

You agree to indemnify, defend, and hold harmless $companyName and its officers, directors, employees, and agents from any claims, damages, losses, or expenses arising from:
• Your use of the App
• Your violation of these Terms
• Your violation of any third-party rights
• Your downloaded content

10. TERMINATION

10.1 We may terminate or suspend your access to the App:
• For violation of these Terms
• For illegal or unauthorized use
• At our sole discretion, with or without notice

10.2 Upon termination:
• Your license to use the App ends
• You must delete the App from your device
• Downloaded content remains subject to original licenses

11. GOVERNING LAW

These Terms shall be governed by and construed in accordance with the laws of [Your Jurisdiction], without regard to conflict of law principles.

12. DISPUTE RESOLUTION

12.1 Informal Resolution
Before filing any legal action, you agree to attempt to resolve disputes informally by contacting us at $companyEmail.

12.2 Binding Arbitration
Any disputes not resolved informally shall be resolved through binding arbitration in accordance with [Arbitration Rules].

12.3 Class Action Waiver
You agree to resolve disputes individually and waive any right to participate in class action lawsuits.

13. SEVERABILITY

If any provision of these Terms is found unenforceable, the remaining provisions will continue in effect.

14. ENTIRE AGREEMENT

These Terms, together with our Privacy Policy, constitute the entire agreement between you and $companyName regarding the App.

15. CONTACT INFORMATION

For questions about these Terms, please contact us:

Email: $companyEmail
Website: $companyWebsite

16. ACKNOWLEDGMENT

BY USING THE APP, YOU ACKNOWLEDGE THAT YOU HAVE READ, UNDERSTOOD, AND AGREE TO BE BOUND BY THESE TERMS OF SERVICE.
''';

  static const String openSourceLicenses = '''
Open Source Licenses

This application uses the following open source libraries:

Flutter
Copyright 2014 The Flutter Authors
Licensed under BSD 3-Clause License
https://flutter.dev

Riverpod
Copyright 2020 Remi Rousselet
Licensed under MIT License
https://riverpod.dev

Dio
Copyright 2018 �� flutterchina.club
Licensed under MIT License
https://pub.dev/packages/dio

SQLite (sqflite)
Copyright 2017 tekartik
Licensed under MIT License
https://pub.dev/packages/sqflite

Cached Network Image
Copyright 2018 Baseflow
Licensed under MIT License
https://pub.dev/packages/cached_network_image

Flutter Local Notifications
Copyright 2018 Michael Bui
Licensed under BSD 3-Clause License
https://pub.dev/packages/flutter_local_notifications

Share Plus
Copyright 2017 The Chromium Authors, Flutter Community
Licensed under BSD 3-Clause License
https://pub.dev/packages/share_plus

URL Launcher
Copyright 2017 The Chromium Authors
Licensed under BSD 3-Clause License
https://pub.dev/packages/url_launcher

Path Provider
Copyright 2017 The Chromium Authors
Licensed under BSD 3-Clause License
https://pub.dev/packages/path_provider

Permission Handler
Copyright 2018 Baseflow
Licensed under MIT License
https://pub.dev/packages/permission_handler

---

Internet Archive (Archive.org)
Content accessed through this app is provided by the Internet Archive.
https://archive.org

The Internet Archive is a non-profit library offering free access to 
researchers, historians, scholars, and the general public.

Content on Archive.org is subject to various licenses including:
• Public Domain
• Creative Commons (various versions)
• Other open licenses

Please check individual items for specific license information.
''';

  static const String aboutApp =
      '''
About $appName

$appName is a mobile application that provides easy access to the vast collection of free content available on the Internet Archive (Archive.org).

Features:
• Search millions of PDFs, books, and documents
• Browse and watch videos from classic films to documentaries
• Download content for offline viewing
• Save your favorite items
• Background downloading with notifications

The Internet Archive is a non-profit digital library offering free access to millions of books, movies, audio files, and more.

This app is not officially affiliated with the Internet Archive.

Developed by $companyName
$companyWebsite

For support or feedback:
$companyEmail
''';
}
