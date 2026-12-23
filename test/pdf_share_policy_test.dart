import 'dart:io';

import 'package:docs_grid/features/about/about_docsgrid_screen.dart';
import 'package:docs_grid/features/tools/document_tools_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('single and multiple PDFs get one caption without changing names, bytes or backup text', () async {
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const share = MethodChannel('dev.fluttercommunity.plus/share');
    final temp = await Directory.systemTemp.createTemp('docsgrid-caption-');
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(share, null);
      await temp.delete(recursive: true);
    });
    messenger.setMockMethodCallHandler(paths, (call) async => temp.path);
    final calls = <Map<dynamic, dynamic>>[];
    messenger.setMockMethodCallHandler(share, (call) async {
      expect(call.method, 'share');
      calls.add(call.arguments as Map);
      return 'test.target';
    });

    final first = await File(p.join(temp.path, 'a.pdf')).writeAsString('%PDF-1.4 first');
    final second = await File(p.join(temp.path, 'b.pdf')).writeAsString('%PDF-1.4 second');
    final service = DocumentToolsService();
    const names = ['Motor Policy.pdf', 'बीमा.PDF'];
    await service.shareStoredPdf(first.path, names.first);
    await service.shareManyStoredPdfs([first.path, second.path], names);
    expect(calls, hasLength(2));
    for (var i = 0; i < calls.length; i++) {
      expect(calls[i]['text'], 'Shared via DocsGrid\nYour Smart PDF Manager\n\n'
          'Organize • View • Share\n\nDownload DocsGrid for Android\n'
          'https://play.google.com/store/apps/details?id=com.docsgrid.mobile');
      final files = (calls[i]['paths'] as List).cast<String>();
      expect(files.map(p.basename), names.take(i + 1));
      expect(calls[i]['mimeTypes'], List.filled(i + 1, 'application/pdf'));
      expect(await File(files.first).readAsString(), '%PDF-1.4 first');
      if (i == 1) expect(await File(files.last).readAsString(), '%PDF-1.4 second');
    }
    expect(await first.readAsString(), '%PDF-1.4 first');
    expect(await second.readAsString(), '%PDF-1.4 second');
    final backup = await File(p.join(temp.path, 'backup.zip')).create();
    await service.shareFile(backup.path, text: 'DocsGrid Full backup');
    expect(calls.last['text'], 'DocsGrid Full backup');
  });

  testWidgets('policy is readable offline and opens only on request', (tester) async {
    const about = MethodChannel('docsgrid/about');
    const url = 'https://arunsonly.github.io/Docs-Grid/privacy.html?v=2';
    final links = <Object?>[];
    messenger.setMockMethodCallHandler(about, (call) async {
      if (call.method == 'installedVersion') return {'version': '1', 'build': '1'};
      expect(call.method, 'openPrivacyPolicy');
      links.add(call.arguments);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(about, null));
    await tester.pumpWidget(const MaterialApp(home: AboutDocsGridScreen()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Privacy Policy'));
    await tester.tap(find.text('Privacy Policy'));
    await tester.pumpAndSettle();
    expect(links, isEmpty);
    expect(find.byType(SelectableText), findsNWidgets(2));
    await tester.tap(find.text('Open policy in browser'));
    await tester.pumpAndSettle();
    expect(links, [url]);
    expect(find.textContaining('Could not open a browser'), findsOneWidget);
    expect(find.byType(SelectableText), findsNWidgets(2));
  });
}
