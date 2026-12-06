import 'package:docs_grid/core/storage/storage_information_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

String _format(Object? value) => value == null ? 'Unavailable' : '$value B';

Map<String, Object?> _data() => {
  'docs': 47, 'pdfBytes': 248, 'folders': 20, 'cache': 16,
  'db': 1, 'backupBytes': 2, 'backupCount': 13, 'free': 24000,
  'root': 'file:///storage/emulated/0/DocsGrid',
};

Future<void> _show(WidgetTester tester, Map<String, Object?> data,
    {VoidCallback? onClear, Brightness brightness = Brightness.light}) async {
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: Scaffold(body: StorageInformationContent(
      data: data, formatSize: _format, onClearCache: onClear,
    )),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('storage overview retains the measured total and all library values',
      (tester) async {
    var cleared = 0;
    await _show(tester, _data(), onClear: () => cleared++);
    expect(find.text('267 B'), findsOneWidget);
    expect(find.text('24000 B'), findsOneWidget);
    expect(find.text('248 B'), findsOneWidget);
    expect(find.text('2 B'), findsOneWidget);
    expect(find.text('16 B'), findsOneWidget);
    expect(find.text('1 B'), findsOneWidget);
    final list = find.byType(ListView);
    await tester.scrollUntilVisible(find.text('Your library'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('47'), findsOneWidget);
    expect(find.text('20'), findsOneWidget);
    expect(find.text('13'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Clear cache'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Internal storage'), findsOneWidget);
    expect(find.text('DocsGrid'), findsOneWidget);
    expect(find.text('Free up to 16 B'), findsOneWidget);
    await tester.tap(find.text('Clear cache'));
    await tester.pump();
    expect(cleared, 1);
    expect(list, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unavailable backup size never produces a misleading total; zero cache disabled',
      (tester) async {
    final data = _data()
      ..['backupBytes'] = null
      ..['backupCount'] = null
      ..['cache'] = 0
      ..['free'] = null
      ..['root'] = null;
    await _show(tester, data, brightness: Brightness.dark);
    expect(find.byKey(const ValueKey('storage-usage-total')), findsNothing);
    expect(find.text('Total unavailable. Some storage details could not be read.'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Clear cache'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('No preview files to clear'), findsOneWidget);
    final clear = find.ancestor(
      of: find.text('Clear cache'),
      matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
    );
    expect(tester.widget<OutlinedButton>(clear).onPressed, isNull);
    expect(find.byTooltip('Copy storage location'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow screen with larger text keeps storage controls accessible',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _show(tester, _data());
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Clear cache'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Clear cache'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('copy location retains real path without displaying file URI',
      (tester) async {
    String? copied;
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await _show(tester, _data());
    await tester.scrollUntilVisible(find.byTooltip('Copy storage location'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('file:///storage/emulated/0/DocsGrid'), findsNothing);
    await tester.tap(find.byTooltip('Copy storage location'));
    await tester.pumpAndSettle();
    expect(copied, '/storage/emulated/0/DocsGrid');
    expect(tester.takeException(), isNull);
  });
}
