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
          build is! String || build.trim().isEmpty) return null;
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
                    errorBuilder: (_, __, ___) => Icon(Icons.folder_copy_outlined, size: 76, color: scheme.primary))),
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
            const SizedBox(height: 8),
          ]),
        ),
      ]),
    );
  }
}
