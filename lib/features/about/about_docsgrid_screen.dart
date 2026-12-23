import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class InstalledAppVersion {
  const InstalledAppVersion(this.version, this.build);
  final String version, build;

  static const _channel = MethodChannel('docsgrid/about');
  static Future<InstalledAppVersion?> read() async {
    try {
      final values = await _channel.invokeMapMethod<String, dynamic>('installedVersion');
      final version = values?['version'];
      final build = values?['build'];
      if (version is! String || version.trim().isEmpty ||
          build is! String || build.trim().isEmpty) { return null; }
      return InstalledAppVersion(version, build);
    } catch (_) {
      // Never display a guessed version when platform metadata is unavailable.
      return null;
    }
  }
}

class AboutDocsGridScreen extends StatefulWidget {
  const AboutDocsGridScreen({super.key});

  @override
  State<AboutDocsGridScreen> createState() => _AboutDocsGridScreenState();
}

class _AboutDocsGridScreenState extends State<AboutDocsGridScreen> {
  late final Future<InstalledAppVersion?> _version = InstalledAppVersion.read();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('About DocsGrid')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(
          color: scheme.surfaceContainerLow,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22),
            side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.35))),
          child: Column(children: [
            Padding(padding: const EdgeInsets.fromLTRB(20, 28, 20, 22),
              child: Column(children: [
                ClipRRect(borderRadius: BorderRadius.circular(20),
                  child: Image.asset('assets/docsgrid_icon.png', width: 76, height: 76,
                    cacheWidth: 228, cacheHeight: 228, filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => Icon(Icons.folder_copy_outlined, size: 76, color: scheme.primary))),
                const SizedBox(height: 16),
                Text('DocsGrid', style: theme.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text('Smart Document Manager', style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center),
              ]),
            ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            FutureBuilder<InstalledAppVersion?>(future: _version, builder: (context, snapshot) {
              final version = snapshot.data;
              return ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('Current Version', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(version == null
                  ? (snapshot.connectionState == ConnectionState.done ? 'Version unavailable' : 'Checking version…')
                  : 'Build ${version.build}'),
                trailing: version == null ? null : Text(version.version,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
              );
            }),
            const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              leading: Icon(Icons.explore_outlined, color: scheme.primary),
              title: const Text('App Tour', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('Discover how DocsGrid works'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).pop(true),
            ),
            const Divider(height: 1, indent: 16, endIndent: 16),
            ListTile(
              leading: Icon(Icons.privacy_tip_outlined, color: scheme.primary),
              title: const Text('Privacy Policy', style: TextStyle(fontWeight: FontWeight.w600)),
              subtitle: const Text('How DocsGrid handles your information'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push<void>(MaterialPageRoute(
                builder: (_) => const _PrivacyPolicyScreen(),
              )),
            ),
            const SizedBox(height: 8),
          ]),
        ),
      ]),
    );
  }
}

// Offline copy of the public arunsonly.github.io policy (9 December 2026).
// Keep this copy synchronized when the public policy changes.
class _PrivacyPolicyScreen extends StatelessWidget {
  const _PrivacyPolicyScreen();

  static const _url = 'https://arunsonly.github.io/Docs-Grid/privacy.html?v=2';

  Future<void> _openPolicy(BuildContext context) async {
    const channel = MethodChannel('docsgrid/about');
    try {
      if (await channel.invokeMethod<bool>('openPrivacyPolicy', _url) == true) {
        return;
      }
    } on PlatformException {
      // The offline text and selectable address remain available.
    } on MissingPluginException {
      // No browser integration on this platform.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open a browser. Copy the link or read the policy below.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Privacy Policy')),
    body: ListView(padding: const EdgeInsets.all(20), children: [
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => _openPolicy(context),
          icon: const Icon(Icons.open_in_new),
          label: const Text('Open policy in browser'),
        ),
      ),
      const SelectableText(_url),
      const SizedBox(height: 16),
      const SelectableText(_privacyPolicy),
    ]),
  );
}

const _privacyPolicy = r'''Privacy Policy
Last updated: 9 December 2026
Application: DocsGrid
Android package: com.docsgrid.mobile

1. Introduction
DocsGrid is an offline-first document management application that helps you organise, access, manage and back up PDF documents. This policy describes how the current application accesses, uses, stores and shares information.

2. Information accessed and stored
DocsGrid processes information on your device to provide its features, including:
• PDF documents, file names, folder locations and file metadata;
• Categories, tags, favourites, recent activity and document history;
• Personal notes, linked documents and document versions;
• Expiry dates, reminders, app preferences and backup records;
• Limited local diagnostic information used to troubleshoot errors.

DocsGrid does not require an online account to use its document management features.

3. Device permissions
• All Files Access: On Android, broad storage access supports the core document management functions, including finding PDFs in accessible folders, organising, moving and backing up documents. Access is subject to the device's storage restrictions and the permissions you grant.
• Storage and media access: The app's file-selection components may declare storage and media permissions, depending on Android version. The document library is designed around PDF management, not collecting your media for advertising.
• Notifications: To deliver document reminders and expiry alerts.
• Device authentication: To enable optional App Lock using device-managed credentials or supported biometrics.
• Background processing and device restart: To support scheduled local database backups and reminder scheduling.

You can manage applicable permissions in your device settings. Revoking a permission may limit the related functions.

4. Data collection, use and sharing
The current app processes documents and associated information locally. It does not operate a developer-hosted document storage service or automatically upload your PDFs to a developer server. DocsGrid does not sell personal information or use your documents for advertising or behavioural profiling.
If you choose to share, export or open a document using another app, or select an external storage provider, the selected recipient or service handles the information under its own privacy practices. Your device or storage provider may independently synchronise or back up files according to your settings.
If you contact us by email, we receive the information you choose to provide, including your email address and message, and use it to respond to your enquiry and address support or privacy requests. Email services may process that correspondence. Please avoid sending confidential documents unless necessary. We retain correspondence as needed to resolve your enquiry and meet applicable legal obligations; you can request deletion using the contact details below.

5. Advertising and analytics
The current application does not include advertising or dedicated third-party advertising or analytics SDKs. Diagnostic logs are maintained locally rather than automatically sent to the developer.

6. Backup and restore
DocsGrid supports local database backups, including scheduled backups where available, and user-initiated document backups. Backup archives can contain personal information, documents and metadata. Protect these files and choose storage destinations carefully. External storage providers may have independent synchronisation and retention settings.

7. Data security
Optional App Lock uses the device's authentication system. DocsGrid does not directly collect or store biometric templates, fingerprints or device authentication passwords. App Lock protects the application interface; it does not independently encrypt PDF files or prevent other authorised apps from accessing shared storage. Use appropriate device security and protect your exported documents and backups.

8. Data retention and deletion
Documents and related information remain on your device until removed by you or through applicable device storage operations. You can manage documents using the application's deletion features and Recycle Bin. To permanently remove a recycled document, use the applicable permanent deletion option. Copies in external folders or backup archives may need to be deleted separately.
Uninstalling DocsGrid or clearing its application data may remove app-private information. Documents and backups in shared or external storage can remain after uninstalling. Local diagnostic logs are subject to size and retention limits. No online DocsGrid account is required. For assistance with data deletion or privacy requests, contact us below.

9. Children's privacy
DocsGrid is a general-purpose document management application, not specifically designed for children. The current app does not require age information or an online account.

10. Changes to this policy
We may update this policy to reflect changes in app functionality, data handling practices or legal requirements. The revised policy and update date will be available on this page.

11. Contact
For questions, support, privacy concerns or requests concerning DocsGrid, contact the developer at theepsilon.in@gmail.com.''';
