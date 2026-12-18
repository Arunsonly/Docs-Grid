import 'package:docs_grid/features/documents/presentation/document_thumbnail.dart';
import 'package:docs_grid/features/documents/presentation/phone_storage_browser_screen.dart';
import 'package:docs_grid/core/widgets/storage_sort_controls.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  void setTestViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding.zero;
    tester.view.viewPadding = FakeViewPadding.zero;
    tester.view.viewInsets = FakeViewPadding.zero;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('Phone distinguishes unknown metadata from a real empty file and refreshes the same URI',
      (tester) async {
    setTestViewport(tester);
    Widget browser(bool repaired) => MaterialApp(home: Scaffold(body: PhoneStorageBrowserScreen(
      embedded: true, rootName: 'Internal Storage', onOpenPdf: (_, _) async {},
      entries: [
        {'name': 'Policy.pdf', 'uri': 'content://media/55', 'folderPath': 'Internal/ad',
         'sizeKnown': repaired, 'sizeBytes': repaired ? 168626 : 0,
         'lastModified': repaired ? DateTime(2024, 4, 3, 12, 34).millisecondsSinceEpoch : 0},
        {'name': 'Empty.pdf', 'uri': 'content://media/56', 'folderPath': 'Internal/ad',
         'sizeKnown': true, 'sizeBytes': 0},
      ],
    )));
    await tester.pumpWidget(browser(false));
    await tester.tap(find.byKey(const ValueKey('phone-folder-ad')));
    await tester.pumpAndSettle();
    expect(find.text('Date unavailable · Size unavailable'), findsOneWidget);
    expect(find.text('Date unavailable · 0 B'), findsOneWidget);
    await tester.pumpWidget(browser(true));
    await tester.pumpAndSettle();
    expect(find.text('03-Apr-2024 12:34 · 164.7 KB'), findsOneWidget);
    expect(find.textContaining('Size unavailable'), findsNothing);
  });

  testWidgets('Phone search right-side sorting keeps search and orders PDFs by Name/Date',
      (tester) async {
    setTestViewport(tester);
    final oldDate = DateTime(2026, 11, 10).millisecondsSinceEpoch;
    final newDate = DateTime(2026, 11, 17).millisecondsSinceEpoch;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PhoneStorageBrowserScreen(
          embedded: true,
          rootName: 'Internal Storage',
          entries: [
            {
              'name': 'Insurance',
              'uri': '',
              'path': 'Internal/Insurance',
              'isDirectory': true,
              'pdfCount': 2,
            },
            {
              'name': 'Alpha.pdf', 'uri': 'content://a',
              'path': 'Internal/Insurance',
              'folderPath': 'Internal/Insurance',
              'isDirectory': false, 'lastModified': newDate,
            },
            {
              'name': 'Zulu.pdf', 'uri': 'content://z',
              'path': 'Internal/Insurance',
              'folderPath': 'Internal/Insurance',
              'isDirectory': false, 'lastModified': oldDate,
            },
          ],
          onOpenPdf: (_, _) async {},
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('phone-folder-Insurance')));
    await tester.pumpAndSettle();

    double yOf(String title) => tester.getTopLeft(find.text(title)).dy;
    expect(yOf('Alpha.pdf'), lessThan(yOf('Zulu.pdf')),
        reason: 'Default Phone list retains existing Name ascending order.');

    await tester.tap(find.byKey(const ValueKey('storage-sort-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Date'));
    await tester.pumpAndSettle();
    expect(yOf('Zulu.pdf'), lessThan(yOf('Alpha.pdf')),
        reason: 'Ascending Date puts older PDF first.');

    await tester.tap(find.byKey(const ValueKey('storage-sort-direction')));
    await tester.pumpAndSettle();
    expect(yOf('Alpha.pdf'), lessThan(yOf('Zulu.pdf')),
        reason: 'Descending Date puts newer PDF first.');

    await tester.tap(find.byKey(const ValueKey('storage-sort-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Name'));
    await tester.pumpAndSettle();
    expect(yOf('Zulu.pdf'), lessThan(yOf('Alpha.pdf')),
        reason: 'Descending Name works without resetting arrow.');

    await tester.enterText(find.byType(TextField), 'Zulu');
    await tester.pumpAndSettle();
    expect(find.text('Zulu.pdf'), findsOneWidget);
    expect(find.text('Alpha.pdf'), findsNothing);
    expect(find.byKey(const ValueKey('storage-sort-filter')), findsOneWidget);
  });

  testWidgets('Phone folder list sorts by most recently modified PDF in each folder',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PhoneStorageBrowserScreen(
          embedded: true,
          rootName: 'Internal Storage',
          entries: [
            {
              'name': 'Alpha.pdf', 'uri': 'content://a',
              'path': 'Internal/Alpha', 'folderPath': 'Internal/Alpha',
              'isDirectory': false, 'lastModified': 1794904000000,
            },
            {
              'name': 'Zulu.pdf', 'uri': 'content://z',
              'path': 'Internal/Zulu', 'folderPath': 'Internal/Zulu',
              'isDirectory': false, 'lastModified': 1700000000000,
            },
          ],
          onOpenPdf: (_, _) async {},
        ),
      ),
    ));
    double yOf(String title) => tester.getTopLeft(find.text(title)).dy;
    expect(yOf('Alpha'), lessThan(yOf('Zulu')));
    await tester.tap(find.byKey(const ValueKey('storage-sort-filter')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Date'));
    await tester.pumpAndSettle();
    expect(yOf('Zulu'), lessThan(yOf('Alpha')));
    await tester.tap(find.byKey(const ValueKey('storage-sort-direction')));
    await tester.pumpAndSettle();
    expect(yOf('Alpha'), lessThan(yOf('Zulu')));
  });


  
    testWidgets('lists only folders with direct PDFs and opens that folder PDFs',
      (tester) async {
    setTestViewport(tester);
    String? openedUri;
    String? openedName;
    final entries = <Map<String, Object?>>[
      {'name': 'Work Files', 'uri': '', 'folderPath': '', 'path': 'Work Files', 'isDirectory': true},
      {'name': 'Archived Files', 'uri': '', 'folderPath': 'Work Files', 'path': 'Work Files/Archived Files', 'isDirectory': true},
      {'name': 'Empty Folder', 'uri': '', 'folderPath': '', 'path': 'Empty Folder', 'isDirectory': true},
      {'name': 'Policy.pdf', 'uri': 'content://policy', 'folderPath': '', 'path': 'Work Files', 'isDirectory': false, 'sizeBytes': 128, 'lastModified': 1700000000000},
      {'name': 'Archived Filesd.pdf', 'uri': 'content://archive', 'folderPath': '', 'path': 'Work Files/Archived Files', 'isDirectory': false, 'sizeBytes': 256},
      {'name': 'Root.pdf', 'uri': 'content://root', 'folderPath': '', 'path': '', 'isDirectory': false},
    ];

    await tester.pumpWidget(MaterialApp(
      home: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: entries,
        onOpenPdf: (uri, name) async {
          openedUri = uri;
          openedName = name;
        },
      ),
    ));

    expect(find.text('Work Files'), findsOneWidget);
    expect(find.text('Archived Files'), findsOneWidget);
    expect(find.text('Empty Folder'), findsNothing);
    expect(find.text('Policy.pdf'), findsNothing);
    expect(find.text('Root.pdf'), findsNothing);
    expect(find.text('Internal'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('phone-folder-Work Files')));
    await tester.pumpAndSettle();
    expect(find.text('Policy.pdf'), findsOneWidget);
    expect(find.text('Archived Filesd.pdf'), findsNothing);
    final preview = tester.widget<DocumentThumbnail>(
        find.byType(DocumentThumbnail).first);
    expect(preview.storagePath, 'content://policy');
    expect(preview.sourceLastModifiedMillis, 1700000000000);

    await tester.tap(find.text('Policy.pdf'));
    await tester.pumpAndSettle();
    expect(openedUri, 'content://policy');
    expect(openedName, 'Policy.pdf');

    await tester.tap(find.byTooltip('Back to folders'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('phone-folder-Internal')));
    await tester.pumpAndSettle();
    expect(find.text('Root.pdf'), findsOneWidget);
    await tester.tap(find.text('Root.pdf'));
    await tester.pumpAndSettle();
    expect(openedUri, 'content://root');
  });

  testWidgets('opened folder shows its own PDF count, modified date and size', (tester) async {
    setTestViewport(tester);
    final modifiedAt = DateTime(2026, 11, 11, 19, 26).millisecondsSinceEpoch;
    await tester.pumpWidget(MaterialApp(
      home: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: [
          {
            'name': 'Download',
            'uri': '',
            'folderPath': 'Internal',
            'path': 'Internal/Download',
            'isDirectory': true,
            'pdfCount': 1,
            'sizeBytes': 126976,
          },
          {
            'name': 'Policy.pdf',
            'uri': 'content://download/policy',
            'folderPath': 'Internal/Download',
            'path': 'Internal/Download',
            'isDirectory': false,
            'sizeBytes': 126976,
            'lastModified': modifiedAt,
          },
        ],
        onOpenPdf: (_, _) async {},
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('phone-folder-Download')));
    await tester.pumpAndSettle();
    expect(find.text('Policy.pdf'), findsOneWidget);
    expect(find.text('1 PDFs'), findsOneWidget);
    expect(tester.widget<Text>(find.text('Policy.pdf')).maxLines, 2);
    expect(find.textContaining('11-Nov-2026 19:26'), findsOneWidget);
    expect(find.textContaining('124.0 KB'), findsOneWidget);
  });

  testWidgets('name search never matches PDFs or child folders solely by ancestor path', (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(home:PhoneStorageBrowserScreen(
      rootName:'Internal Storage', entries:const [
        {'name':'Unrelated.pdf','uri':'content://unrelated','folderPath':'Internal/Insurance','isDirectory':false},
        {'name':'Also unrelated.pdf','uri':'content://child','folderPath':'Internal/Insurance/Child','isDirectory':false},
        {'name':'Insurance Certificate.pdf','uri':'content://certificate','folderPath':'Internal/Download','isDirectory':false},
      ], onOpenPdf:(_,_) async {},
    )));
    await tester.enterText(find.byType(TextField),'Insurance');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-folder-Insurance')),findsOneWidget);
    expect(find.byKey(const ValueKey('phone-folder-Insurance/Child')),findsNothing);
    expect(find.text('Insurance Certificate.pdf'),findsOneWidget);
    expect(find.text('Unrelated.pdf'),findsNothing);
    expect(find.text('Also unrelated.pdf'),findsNothing);
  });

  testWidgets('search finds PDFs across phone folders from the root view',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: const [
          {
            'name': 'Policy-2026.pdf',
            'uri': 'content://policy-2026',
            'folderPath': 'Internal/Insurance',
            'path': 'Internal/Insurance',
            'isDirectory': false,
          },
          {
            'name': 'Vehicle-Quote.pdf',
            'uri': 'content://vehicle',
            'folderPath': 'Internal/Motor',
            'path': 'Internal/Motor',
            'isDirectory': false,
          },
          {
            'name': 'Insurance',
            'uri': '',
            'folderPath': 'Internal',
            'path': 'Internal/Insurance',
            'isDirectory': true,
            'pdfCount': 1,
          },
        ],
        onOpenPdf: (_, _) async {},
      ),
    ));

    await tester.enterText(
      find.byType(TextField),
      'Policy-2026',
    );
    await tester.pumpAndSettle();
    expect(find.text('Policy-2026.pdf'), findsOneWidget);
    expect(find.text('Vehicle-Quote.pdf'), findsNothing);
  });

  testWidgets('does not show a parent folder when PDFs exist only in a nested folder',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: const [
          {
            'name': 'Android',
            'uri': '',
            'folderPath': 'Internal',
            'path': 'Internal/Android',
            'isDirectory': true,
            'pdfCount': 0,
          },
          {
            'name': 'data',
            'uri': '',
            'folderPath': 'Internal/Android',
            'path': 'Internal/Android/data',
            'isDirectory': true,
            'pdfCount': 1,
          },
          {
            'name': 'Nested.pdf',
            'uri': 'content://nested',
            'folderPath': 'Internal/Android/data',
            'path': 'Internal/Android/data',
            'isDirectory': false,
          },
        ],
        onOpenPdf: (_, _) async {},
      ),
    ));
    expect(find.text('Android'), findsNothing);
    expect(find.text('data'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-folder-Android/data')));
    await tester.pumpAndSettle();
    expect(find.text('Nested.pdf'), findsOneWidget);
  });

  testWidgets('embedded Phone browser stays in place and returns to folder list',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        embedded: true,
        entries: const [
          {
            'name': 'Policies',
            'uri': '',
            'folderPath': 'Internal',
            'path': 'Internal/Policies',
            'isDirectory': true,
            'pdfCount': 1,
          },
          {
            'name': 'Policy.pdf',
            'uri': 'content://policy',
            'folderPath': 'Internal/Policies',
            'path': 'Internal/Policies',
            'isDirectory': false,
          },
        ],
        onOpenPdf: (_, _) async {},
        ),
      ),
    ));

    await tester.tap(find.byKey(const ValueKey('phone-folder-Policies')));
    await tester.pumpAndSettle();
    expect(find.text('Policy.pdf'), findsOneWidget);
    await tester.tap(find.byTooltip('Back to folders'));
    await tester.pumpAndSettle();
    expect(find.text('Policies'), findsOneWidget);
  });

  testWidgets('Phone returns to the same folder-list scroll position',
      (tester) async {
    setTestViewport(tester);
    final entries = List<Map<String, Object?>>.generate(80, (i) {
      final name = 'Folder_${i.toString().padLeft(3, '0')}';
      return {
        'name': 'Policy.pdf', 'uri': 'content://phone/$i',
        'folderPath': 'Internal/$name', 'path': 'Internal/$name',
        'isDirectory': false,
      };
    });
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: entries,
        embedded: true,
        onOpenPdf: (_, _) async {},
      )),
    ));
    await tester.pumpAndSettle();
    final target = find.byKey(const ValueKey('phone-folder-Folder_065'));
    await tester.scrollUntilVisible(target, 480,
        scrollable: find.byType(Scrollable).last, maxScrolls: 40);
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(
        find.byType(Scrollable).last).position.pixels;
    expect(offset, greaterThan(0));
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(find.text('Policy.pdf'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(target, findsOneWidget);
    expect(tester.state<ScrollableState>(
        find.byType(Scrollable).last).position.pixels, closeTo(offset, 1));
  });

  testWidgets('Phone Back clears search before folder navigation or Home',
      (tester) async {
    setTestViewport(tester);
    var rootBacks = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        embedded: true,
        entries: const [{
          'name': 'Policy.pdf', 'uri': 'content://policy',
          'folderPath': 'Internal/Policies', 'path': 'Internal/Policies',
          'isDirectory': false,
        }],
        onOpenPdf: (_, _) async {},
        onBackAtRoot: () => rootBacks++,
      )),
    ));
    await tester.pumpAndSettle();
    Future<void> searchAndBack() async {
      await tester.enterText(find.byType(TextField), 'fh');
      await tester.pumpAndSettle();
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, isEmpty);
      expect(rootBacks, 0);
    }
    await searchAndBack();
    expect(find.byKey(const ValueKey('phone-folder-Policies')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-folder-Policies')));
    await tester.pumpAndSettle();
    await searchAndBack();
    expect(find.text('Policy.pdf'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-folder-Policies')), findsOneWidget);
    expect(rootBacks, 0);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(rootBacks, 1);
  });

  testWidgets('system back returns to Phone folder list before leaving tab',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PhoneStorageBrowserScreen(
          rootName: 'Internal Storage',
          embedded: true,
          entries: const [
            {
              'name': 'Policies',
              'uri': '',
              'folderPath': 'Internal',
              'path': 'Internal/Policies',
              'isDirectory': true,
              'pdfCount': 1,
            },
            {
              'name': 'Policy.pdf',
              'uri': 'content://policy',
              'folderPath': 'Internal/Policies',
              'path': 'Internal/Policies',
              'isDirectory': false,
            },
          ],
          onOpenPdf: (_, _) async {},
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('phone-folder-Policies')));
    await tester.pumpAndSettle();
    expect(find.text('Policy.pdf'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Policies'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsNothing);
  });

  testWidgets('folder menu shows folder name and full path above its action',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: const [
          {'name': 'Policy.pdf', 'uri': 'content://policy', 'folderPath': '', 'path': 'Documents/Work Files', 'isDirectory': false},
        ],
        onOpenPdf: (_, _) async {},
      ),
    ));

    await tester.tap(find.byTooltip('Folder details and actions'));
    await tester.pumpAndSettle();
    expect(find.text('Work Files'), findsNWidgets(2));
    expect(find.text('Internal Storage/Documents/Work Files'), findsOneWidget);
    expect(find.text('Open folder'), findsOneWidget);
  });

  const actionEntries = <Map<String, Object?>>[
    {
      'name': 'Policy.pdf',
      'uri': 'content://document/policy',
      'folderPath': '',
      'path': 'Personal Documents',
      'isDirectory': false,
      'sizeBytes': 128,
    },
  ];

  Future<void> openActionBrowser(
    WidgetTester tester, {
    Future<bool> Function(String, String)? onMove,
    Future<bool> Function(String, String)? onMoveWithinPhone,
    Future<bool> Function(String, String)? onRename,
    Future<bool> Function(String, String)? onTrash,
    Future<void> Function(String, String)? onShare,
    Future<void> Function(String, String)? onStar,
    Set<String> starred = const <String>{},
  }) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => PhoneStorageBrowserScreen(
                  rootName: 'Phone Storage',
                  entries: actionEntries,
                  onOpenPdf: (_, _) async {},
                  onMovePdf: onMove,
                  onMoveWithinPhone: onMoveWithinPhone,
                  onRenamePdf: onRename,
                  onSharePdf: onShare,
                  onToggleStarPdf: onStar,
                  starredUris: starred,
                  onTrashPdf: onTrash,
                ),
              ),
            ),
            child: const Text('Open browser'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open browser'));
    await tester.pumpAndSettle();

    expect(find.text('Personal Documents'), findsOneWidget);
    await tester.tap(find.text('Personal Documents'));
    await tester.pumpAndSettle();
    expect(find.text('Policy.pdf'), findsOneWidget);
  }

  Future<void> selectAction(WidgetTester tester, String action) async {
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(action).last);
    await tester.pumpAndSettle();
  }


  for (final action in ['Rename', 'Delete']) {
    testWidgets('embedded Phone $action keeps the current folder and refreshes rows',
        (tester) async {
      setTestViewport(tester);
      var entries = <Map<String, Object?>>[
        {'name': 'Policy.pdf', 'uri': 'content://policy',
         'folderPath': 'Internal/Policies', 'isDirectory': false},
      ];
      var refreshes = 0;
      await tester.pumpWidget(MaterialApp(home: Scaffold(
        body: StatefulBuilder(builder: (context, refresh) {
          return PhoneStorageBrowserScreen(
            rootName: 'Internal Storage',
            embedded: true,
            entries: entries,
            onOpenPdf: (_, _) async {},
            onRenamePdf: (_, _) async {
              refresh(() => entries = [
                {'name': 'Renamed.pdf', 'uri': 'content://renamed',
                 'folderPath': 'Internal/Policies', 'isDirectory': false},
              ]);
              return true;
            },
            onTrashPdf: (_, _) async {
              refresh(() => entries = []);
              return true;
            },
            onRefresh: () async { refreshes++; },
          );
        }),
      )));
      await tester.tap(find.byKey(const ValueKey('phone-folder-Policies')));
      await tester.pumpAndSettle();
      await selectAction(tester, action);
      expect(find.byTooltip('Back to folders'), findsOneWidget);
      expect(find.text('Policies'), findsOneWidget);
      expect(find.text('Policy.pdf'), findsNothing);
      expect(find.text(action == 'Rename'
          ? 'Renamed.pdf' : 'No PDF files in this folder.'), findsOneWidget);
      expect(refreshes, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Recent File Location resolves Internal volume prefix to PDF folder',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PhoneStorageBrowserScreen(
          rootName: 'Internal Storage',
          initialPath: 'Internal/Download',
          embedded: true,
          entries: const [
            {
              'name': 'Insurance.pdf',
              'uri': 'content://media/external_primary/file/123',
              'folderPath': 'Internal/Download',
              'path': 'Internal/Download',
              'isDirectory': false,
            },
          ],
          onOpenPdf: (_, _) async {},
        ),
      ),
    ));
    expect(find.text('Insurance.pdf'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
  });

  testWidgets('Phone PDF menu adds Move above Move to Grid without changing other actions',
      (tester) async {
    await openActionBrowser(tester,
      onShare: (_, _) async {},
      onStar: (_, _) async {},
      onRename: (_, _) async => false,
      onMove: (_, _) async => false,
      onMoveWithinPhone: (_, _) async => false,
      onTrash: (_, _) async => false,
    );
    await tester.tap(find.byType(PopupMenuButton<String>));
    await tester.pumpAndSettle();
    final expected = [
      'Share PDF', 'Add to Star', 'Rename',
      'Move', 'Move to Grid', 'Delete', 'File Location', 'Details',
    ];
    for (var index = 0; index < expected.length - 1; index++) {
      expect(tester.getTopLeft(find.text(expected[index])).dy,
          lessThan(tester.getTopLeft(find.text(expected[index + 1])).dy));
    }
    expect(find.byType(PopupMenuItem<String>), findsNWidgets(8));
  });

  testWidgets('Phone Move callback leaves all other actions unchanged',
      (tester) async {
    String? moved;
    await openActionBrowser(tester,
      onMoveWithinPhone: (uri, name) async {
        moved = '$uri|$name';
        return true;
      },
      onMove: (_, _) => throw StateError('Move to Grid must not run'),
    );
    await selectAction(tester, 'Move');
    expect(moved, 'content://document/policy|Policy.pdf');
    expect(find.text('Open browser'), findsOneWidget);
  });

  testWidgets('cancelled Phone Move keeps browser in its current folder',
      (tester) async {
    await openActionBrowser(tester,
      onMoveWithinPhone: (_, _) async => false,
    );
    await selectAction(tester, 'Move');
    expect(find.text('Personal Documents'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsOneWidget);
  });

  testWidgets('Phone Star invokes callback and leaves source file browser open',
      (tester) async {
    var stars = 0;
    await openActionBrowser(tester,
      onStar: (uri, name) async {
        expect(uri, 'content://document/policy');
        expect(name, 'Policy.pdf');
        stars++;
      },
      starred: const <String>{},
    );
    await selectAction(tester, 'Add to Star');
    expect(stars, 1);
    expect(find.text('Policy.pdf'), findsOneWidget);
    expect(find.text('Personal Documents'), findsOneWidget);
  });

  testWidgets('File Location shows existing folder and can open it safely',
      (tester) async {
    await openActionBrowser(tester);
    await selectAction(tester, 'File Location');
    expect(find.text('File Location'), findsOneWidget);
    expect(find.text('Phone Storage/Personal Documents'), findsOneWidget);
    await tester.tap(find.text('Open folder'));
    await tester.pumpAndSettle();
    expect(find.text('Policy.pdf'), findsOneWidget);
  });

  testWidgets('saved Phone Date descending is restored when browser reopens',
      (tester) async {
    // Seed a persisted setting synchronously. Awaiting SharedPreferences.save
    // before the first pump deadlocks under testWidgets' fake async clock.
    SharedPreferences.setMockInitialValues({
      StorageSortPreference.phoneKey:
          '{"field":"date","ascending":false,"explicit":true}',
    });
    await openActionBrowser(tester);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.arrow_downward), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('storage-sort-filter')));
    await tester.pumpAndSettle();
    final dateOption = find.ancestor(
      of: find.text('Date'),
      matching: find.byType(PopupMenuItem<StorageSortField>),
    );
    expect(dateOption, findsOneWidget);
    expect(find.descendant(of: dateOption, matching: find.byIcon(Icons.check)),
        findsOneWidget);
  });

  testWidgets('successful Move closes the stale Phone Storage snapshot', (tester) async {
    await openActionBrowser(tester, onMove: (_, _) async => true);
    await selectAction(tester, 'Move to Grid');
    expect(find.text('Open browser'), findsOneWidget);
    expect(find.text('Phone Storage'), findsNothing);
  });

  testWidgets('duplicate Move keeps the selected folder browser open', (tester) async {
    await openActionBrowser(tester, onMove: (_, _) async => false);
    await selectAction(tester, 'Move to Grid');
    expect(find.text('Personal Documents'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsOneWidget);
  });

  testWidgets('successful Rename closes the stale Phone Storage snapshot', (tester) async {
    await openActionBrowser(tester, onRename: (_, _) async => true);
    await selectAction(tester, 'Rename');
    expect(find.text('Open browser'), findsOneWidget);
    expect(find.text('Phone Storage'), findsNothing);
  });

  testWidgets('failed Rename keeps the selected folder browser open', (tester) async {
    await openActionBrowser(tester, onRename: (_, _) async => false);
    await selectAction(tester, 'Rename');
    expect(find.text('Personal Documents'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsOneWidget);
  });

  testWidgets('successful Recycle Bin move closes the stale browser', (tester) async {
    await openActionBrowser(tester, onTrash: (_, _) async => true);
    await selectAction(tester, 'Delete');
    expect(find.text('Open browser'), findsOneWidget);
    expect(find.text('Phone Storage'), findsNothing);
  });

  testWidgets('Share does not close the selected folder browser', (tester) async {
    await openActionBrowser(tester, onShare: (_, _) async {});
    await selectAction(tester, 'Share PDF');
    expect(find.text('Personal Documents'), findsOneWidget);
    expect(find.text('Policy.pdf'), findsOneWidget);
  });

  testWidgets('Internal root folder is hidden when its only PDF is recycled',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: const <Map<String, Object?>>[
          {
            'name': 'Internal',
            'uri': '',
            'folderPath': '',
            'path': 'Internal',
            'isDirectory': true,
            'pdfCount': 0,
            'isPending': true,
            'trashPdfCount': 1,
          },
        ],
        embedded: true,
        onOpenPdf: (_, _) async {},
      )),
    ));
    expect(find.text('Internal'), findsNothing);
    expect(find.text('0 PDFs · 1 in Recycle Bin'), findsNothing);
  });

  testWidgets('Phone folder is hidden when its last PDF is in Recycle Bin',
      (tester) async {
    setTestViewport(tester);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: PhoneStorageBrowserScreen(
        rootName: 'Internal Storage',
        entries: const <Map<String, Object?>>[
          {
            'name': 'My Policies',
            'uri': '',
            'folderPath': 'Internal',
            'path': 'Internal/My Policies',
            'isDirectory': true,
            'pdfCount': 0,
            'isPending': true,
            'trashPdfCount': 2,
            'sizeBytes': 0,
          },
        ],
        embedded: true,
        onOpenPdf: (_, _) async {},
      )),
    ));
    expect(find.text('My Policies'), findsNothing);
    expect(find.text('0 PDFs · 2 in Recycle Bin'), findsNothing);
    expect(find.byType(DocumentThumbnail), findsNothing);
  });

  testWidgets('Phone long-press keeps top row while floating toolbar sits over tabs',
      (tester) async {
    setTestViewport(tester);
    var opened = 0;
    List<Map<String, Object?>> shared = [];
    const files = <Map<String, Object?>>[
      {'name': 'Policies', 'uri': '', 'path': 'Internal/Policies',
       'isDirectory': true, 'pdfCount': 2},
      {'name': 'Alpha.pdf', 'uri': 'content://alpha',
       'path': 'Internal/Policies', 'folderPath': 'Internal/Policies',
       'isDirectory': false, 'sizeBytes': 1024},
      {'name': 'Beta.pdf', 'uri': 'content://beta',
       'path': 'Internal/Policies', 'folderPath': 'Internal/Policies',
       'isDirectory': false, 'sizeBytes': 2048},
    ];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PhoneStorageBrowserScreen(
          rootName: 'Internal Storage',
          embedded: true,
          entries: files,
          onOpenPdf: (_, _) async { opened++; },
          onShareSelectedPdfs: (chosen) async { shared = chosen; },
        ),
        bottomNavigationBar: BottomNavigationBar(
          items: [
            BottomNavigationBarItem(icon: Icon(Icons.phone_android), label: 'Phone'),
            BottomNavigationBarItem(icon: Icon(Icons.home), label: 'Home'),
            BottomNavigationBarItem(icon: Icon(Icons.folder), label: 'Grid'),
          ],
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('phone-folder-Policies')));
    await tester.pumpAndSettle();
    final alphaThumbnail = find.byKey(const ValueKey('phone-thumbnail-content://alpha'));
    final originalPreviewState = tester.state(alphaThumbnail);
    await tester.longPress(find.text('Alpha.pdf'));
    await tester.pumpAndSettle();

    final bar = find.byKey(const ValueKey('phone-pdf-floating-selection-bar'));
    expect(bar, findsOneWidget);
    expect(tester.getBottomRight(bar).dy,
        lessThan(tester.getTopLeft(find.byType(BottomNavigationBar)).dy));
    expect(find.byTooltip('Back to folders'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byKey(const ValueKey('storage-sort-filter')), findsOneWidget);
    expect(find.text('1 selected'), findsOneWidget);
    expect(opened, 0);
    expect(find.byType(DocumentThumbnail), findsNWidgets(2));
    expect(tester.state(alphaThumbnail), same(originalPreviewState));
    // The selected and unselected previews open independently of the row.
    await tester.tap(alphaThumbnail);
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-thumbnail-content://beta')));
    await tester.pumpAndSettle();
    expect(opened, 2);
    expect(find.text('1 selected'), findsOneWidget);
    await tester.tap(find.text('Beta.pdf'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-pdf-checkbox-content://beta')));
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('phone-pdf-select-all')));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    expect(tester.widgetList<Checkbox>(find.byType(Checkbox))
        .where((box) => box.value == true).length, 2);

    await tester.tap(find.byKey(const ValueKey('phone-pdf-selected-more')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('Selected PDFs: 2'), findsOneWidget);
    expect(find.text('Total PDF size: 3.0 KB'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('phone-pdf-share-selected')));
    await tester.pumpAndSettle();
    expect(shared.map((row) => row['uri']).toSet(),
        {'content://alpha', 'content://beta'});
    expect(opened, 2);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(bar, findsNothing);
    expect(find.text('Alpha.pdf'), findsOneWidget);
    expect(find.byTooltip('Back to folders'), findsOneWidget);
  });

  testWidgets('Phone root search supports selection and invokes batch action once',
      (tester) async {
    setTestViewport(tester);
    var movedCalls = 0;
    var trashCalls = 0;
    var opened = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PhoneStorageBrowserScreen(
          rootName: 'Internal Storage',
          embedded: true,
          entries: const [
            {'name': 'Report-A.pdf', 'uri': 'content://a',
             'path': 'Internal/One', 'folderPath': 'Internal/One',
             'isDirectory': false, 'sizeBytes': 100},
            {'name': 'Report-B.pdf', 'uri': 'content://b',
             'path': 'Internal/Two', 'folderPath': 'Internal/Two',
             'isDirectory': false, 'sizeBytes': 200},
            {'name': 'Hidden.pdf', 'uri': 'content://hidden',
             'path': 'Internal/Report', 'folderPath': 'Internal/Report',
             'isDirectory': false, 'sizeBytes': 300},
          ],
          onOpenPdf: (_, _) async { opened++; },
          onMoveSelectedWithinPhone: (chosen) async {
            movedCalls++;
            expect(chosen.map((row) => row['uri']), unorderedEquals(['content://a', 'content://b']));
            return false; // No sources changed; selection must remain.
          },
          onTrashSelectedPdfs: (chosen) async {
            trashCalls++;
            expect(chosen.map((row) => row['uri']), unorderedEquals(['content://a', 'content://b']));
            return false;
          },
        ),
      ),
    ));
    await tester.enterText(find.byType(TextField), 'Report');
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-folder-Report')), findsOneWidget);
    expect(find.text('Hidden.pdf'), findsNothing);
    await tester.longPress(find.text('Report-A.pdf'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('phone-pdf-floating-selection-bar')), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-pdf-select-all')));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-pdf-move-selected')));
    await tester.pumpAndSettle();
    expect(movedCalls, 1);
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('phone-pdf-delete-selected')));
    await tester.pumpAndSettle();
    expect(trashCalls, 1);
    expect(opened, 0);
  });


  group('Closeout Phone browser missed UI branches', () {
    Map<String,Object?> pdf(String uri,String name,String folder,{int bytes=1048576,int date=1794904000000,String? volume}) =>
      {'uri':uri,'name':name,'folderPath':folder,'path':folder,'isDirectory':false,
       'sizeBytes':bytes,'lastModified':date,'volumeName':?volume};

    Future<void> mount(WidgetTester tester,List<Map<String,Object?>> entries,{bool embedded=true,Future<void> Function(String,String)? onOpen}) async {
      setTestViewport(tester);
      await tester.pumpWidget(MaterialApp(home:Scaffold(body:PhoneStorageBrowserScreen(
        rootName:'Internal Storage',embedded:embedded,entries:entries,
        onOpenPdf:onOpen ?? (_,_) async {},
      ))));
      await tester.pumpAndSettle();
    }
    Future<void> press(WidgetTester tester,Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }
    Future<void> folder(WidgetTester tester,String name) =>
      press(tester,find.byKey(ValueKey('phone-folder-$name')));
    Future<void> menu(WidgetTester tester,String uri,String label) async {
      await press(tester,find.descendant(of:find.byKey(ValueKey('phone-pdf-$uri')),matching:find.byType(PopupMenuButton<String>)));
      await press(tester,find.text(label));
    }

    for(final prefix in ['Internal Storage','INTERNAL STORAGE','internal storage','/Internal Storage//']) {
      testWidgets('Root-relative folder paths retain exact PDF identity: $prefix',(tester) async {
        final opened=<String>[];
        await mount(tester,[pdf('content://root/a','Root policy.pdf','$prefix/Policies')],
          onOpen:(uri,name) async {opened.add('$uri|$name');});
        await folder(tester,'Policies');
        await press(tester,find.text('Root policy.pdf'));
        expect(opened,['content://root/a|Root policy.pdf']);
      });
    }
    for(final volume in ['1234-ABCD','ABCD-1234','sdcard2']) {
      testWidgets('Root-level removable volume is not merged with internal storage: $volume',(tester) async {
        await mount(tester,[pdf('content://sd/a','External.pdf','',volume:volume),
          pdf('content://internal/a','Internal.pdf','',volume:'external_primary')]);
        await folder(tester,'External storage $volume');
        expect(find.text('External.pdf'),findsOneWidget);
        expect(find.text('Internal.pdf'),findsNothing);
      });
    }
    testWidgets('New directory timestamp overrides older direct PDF date for sorting',(tester) async {
      await mount(tester,[
        pdf('content://a','A.pdf','Internal/A',date:1700000000000),
        pdf('content://b','B.pdf','Internal/B',date:1750000000000),
        {'isDirectory':true,'path':'Internal/A','pdfCount':1,'lastModified':1794904000000},
      ]);
      await press(tester,find.byKey(const ValueKey('storage-sort-filter')));
      await press(tester,find.text('Date'));
      final a=find.byKey(const ValueKey('phone-folder-A'));
      final b=find.byKey(const ValueKey('phone-folder-B'));
      expect(tester.getTopLeft(b).dy,lessThan(tester.getTopLeft(a).dy));
      await press(tester,find.byKey(const ValueKey('storage-sort-direction')));
      expect(tester.getTopLeft(a).dy,lessThan(tester.getTopLeft(b).dy));
    });
    for(final reverse in [false,true]) {
      testWidgets('Identical names and dates have deterministic URI tie-break: reversed input=$reverse',(tester) async {
        final rows=[pdf('content://same/b','Same.pdf','Internal/Policies'),pdf('content://same/a','Same.pdf','Internal/Policies')];
        await mount(tester,reverse?rows.reversed.toList():rows);
        await folder(tester,'Policies');
        expect(tester.getTopLeft(find.byKey(const ValueKey('phone-pdf-content://same/a'))).dy,
          lessThan(tester.getTopLeft(find.byKey(const ValueKey('phone-pdf-content://same/b'))).dy));
      });
    }
    for(final (bytes,label) in [(1048576,'1.0 MB'),(2621440,'2.5 MB'),(1073741823,'1024.0 MB'),(1073741824,'1.00 GB')]) {
      testWidgets('Phone file size boundary $bytes renders $label',(tester) async {
        await mount(tester,[pdf('content://size','Size.pdf','Internal/Policies',bytes:bytes)]);
        await folder(tester,'Policies');
        expect(find.textContaining(label),findsWidgets);
      });
    }


    testWidgets('ABC Phone explicit Load more reveals remaining files',(t) async {
      await mount(t,[for(var i=0;i<61;i++)pdf('content://paged/$i','Contract $i.pdf','Internal/Policies')]);
      await folder(t,'Policies');
      t.view.physicalSize=Size(1000,16000*t.view.devicePixelRatio);
      await t.pumpAndSettle();
      final next=find.byKey(const ValueKey('phone-next-page'));
      await press(t,next);
      expect(next,findsNothing);
      expect(find.textContaining('Contract '),findsNWidgets(61));
    });

    testWidgets('ABC Phone Clear search restores both matching and hidden siblings',(t) async {
      await mount(t,[pdf('content://a','Alpha.pdf','Internal/Policies'),pdf('content://b','Beta.pdf','Internal/Policies')]);
      await folder(t,'Policies');
      await t.enterText(find.byType(TextField),'Beta');
      await t.pumpAndSettle();
      expect(find.text('Alpha.pdf'),findsNothing);
      await press(t,find.byTooltip('Clear search'));
      expect(find.text('Alpha.pdf'),findsOneWidget);
      expect(find.text('Beta.pdf'),findsOneWidget);
    });
    testWidgets('ABC empty Phone refresh actions call the provider once each',(t) async {
      var calls=0;
      setTestViewport(t);
      await t.pumpWidget(MaterialApp(home:PhoneStorageBrowserScreen(
        rootName:'Internal Storage',embedded:false,entries:const [],
        onOpenPdf:(_,_) async {},onRefresh:() async {calls++;})));
      await t.pumpAndSettle();
      await press(t,find.text('Open Phone storage'));
      expect(calls,1);
      await press(t,find.byTooltip('Refresh Phone storage'));
      expect(calls,2);
    });

    for(final query in ['Alpha','alpha','ALPHA']) {
      testWidgets('Folder search limits selected URIs to matching name: $query',(tester) async {
        await mount(tester,[pdf('content://a','Alpha.pdf','Internal/Policies'),pdf('content://b','Beta.pdf','Internal/Policies')]);
        await folder(tester,'Policies');
        await tester.enterText(find.byType(TextField),query);
        await tester.pumpAndSettle();
        await tester.longPress(find.text('Alpha.pdf'));
        await tester.pumpAndSettle();
        expect(find.text('1 selected'),findsOneWidget);
        expect(find.text('Beta.pdf'),findsNothing);
        await press(tester,find.byKey(const ValueKey('phone-pdf-select-all')));
        expect(find.text('1 selected'),findsNothing);
      });
    }
    testWidgets('Root search matches folder name for select-all scope',(tester) async {
      await mount(tester,[pdf('content://a','Alpha.pdf','Internal/Renewals'),pdf('content://b','Beta.pdf','Internal/Renewals')]);
      await tester.enterText(find.byType(TextField),'Renewals');
      await tester.pumpAndSettle();
      final target=find.byKey(const ValueKey('phone-folder-Renewals'));
      // The root search may show the folder rather than its descendants.
      // Verify the actual folder-scoped selection when that is the result.
      if(target.evaluate().isNotEmpty) {
        await press(tester,target);
        await tester.enterText(find.byType(TextField),'');
        await tester.pumpAndSettle();
      }
      await tester.longPress(find.text('Alpha.pdf'));
      await tester.pumpAndSettle();
      await press(tester,find.byKey(const ValueKey('phone-pdf-select-all')));
      expect(find.text('2 selected'),findsOneWidget);
    });
    testWidgets('PDF Details opens exact metadata from browser action menu',(tester) async {
      await mount(tester,[pdf('content://details','Audit details.pdf','Internal/Policies')]);
      await folder(tester,'Policies');
      await menu(tester,'content://details','Details');
      final dialog=find.byType(AlertDialog);
      expect(find.descendant(of:dialog,matching:find.text('Audit details.pdf')),findsOneWidget);
      expect(find.descendant(of:dialog,matching:find.text('Phone Storage')),findsOneWidget);
      await press(tester,find.text('Close'));
      expect(dialog,findsNothing);
    });
    testWidgets('External File Location uses original volume and Close preserves current folder',(tester) async {
      await mount(tester,[pdf('content://external/details','External details.pdf','External storage 1234/Policies')]);
      await folder(tester,'External storage 1234/Policies');
      await menu(tester,'content://external/details','File Location');
      expect(find.text('External storage 1234/Policies'),findsOneWidget);
      await press(tester,find.text('Close'));
      expect(find.byType(AlertDialog),findsNothing);
      expect(find.text('External details.pdf'),findsOneWidget);
    });
    for(final query in ['Alpha','Beta','No results']) {
      testWidgets('Deleting search text restores previous folder rows: $query',(tester) async {
        await mount(tester,[pdf('content://a','Alpha.pdf','Internal/Alpha'),pdf('content://b','Beta.pdf','Internal/Beta')]);
        await tester.enterText(find.byType(TextField),query);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField),'');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('phone-folder-Alpha')),findsOneWidget);
        expect(find.byKey(const ValueKey('phone-folder-Beta')),findsOneWidget);
      });
    }
    testWidgets('Folder menu Open folder reaches same direct PDF list',(tester) async {
      await mount(tester,[pdf('content://folder','Folder policy.pdf','Internal/Policies')]);
      await press(tester,find.byTooltip('Folder details and actions'));
      await press(tester,find.text('Open folder'));
      expect(find.text('Folder policy.pdf'),findsOneWidget);
    });
    testWidgets('Standalone browser system back clears search before leaving folder',(tester) async {
      await mount(tester,[pdf('content://a','Alpha.pdf','Internal/Policies'),pdf('content://b','Beta.pdf','Internal/Policies')],embedded:false);
      await folder(tester,'Policies');
      await tester.enterText(find.byType(TextField),'Alpha');
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Beta.pdf'),findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('phone-folder-Policies')),findsOneWidget);
    });
    testWidgets('Progressive next page retains loaded PDF count and reveals later rows',(tester) async {
      await mount(tester,[for(var i=0;i<61;i++)pdf('content://paged/$i','Policy ${i.toString().padLeft(3,'0')}.pdf','Internal/Policies')]);
      await folder(tester,'Policies');
      expect(find.text('61 PDFs'),findsOneWidget);
      final scrollable=find.descendant(of:find.byType(ListView).last,matching:find.byType(Scrollable)).first;
      await tester.scrollUntilVisible(find.text('Policy 060.pdf'),460,scrollable:scrollable,maxScrolls:30);
      await tester.pumpAndSettle();
      expect(find.text('Policy 060.pdf'),findsOneWidget);
      expect(find.text('61 PDFs'),findsOneWidget);
    });
  });

}
