import 'package:docs_grid/features/documents/presentation/home_phone_search_selection.dart';
import 'package:docs_grid/features/documents/presentation/documents_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('Select All includes separate folders and identical filenames by URI', () {
    final a = <String, Object?>{
      'uri': 'content://pdf/1', 'name': 'Policy25.pdf', 'folderPath': 'Download',
    };
    final b = <String, Object?>{
      'uri': 'content://pdf/2', 'name': 'Policy25.pdf', 'folderPath': 'WhatsApp',
    };
    final c = <String, Object?>{
      'uri': 'content://pdf/3', 'name': 'Motor25.pdf', 'folderPath': 'Insurance',
    };
    final matches = [a, b, c, Map<String, Object?>.of(a)];
    final all = homePhoneSearchUris(matches);
    expect(all, {'content://pdf/1', 'content://pdf/2', 'content://pdf/3'});
    expect(selectedHomePhoneSearchRows(matches, all), [a, b, c]);
    expect(selectedHomePhoneSearchRows(matches, {'content://pdf/2'}), [b]);
  });

  test('stale, hidden and invalid URI rows never enter a batch action', () {
    final current = <String, Object?>{
      'uri': 'content://pdf/current', 'name': 'Current.pdf', 'folderPath': 'Download',
    };
    final matches = [current, <String, Object?>{'uri': ''}, <String, Object?>{}];
    expect(selectedHomePhoneSearchRows(matches, {
      'content://pdf/old', '', 'content://pdf/current',
    }), [current]);
    expect(homePhoneSearchUris(matches), {'content://pdf/current'});
  });

  testWidgets('Home Android Back clears search before background callback', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var rootBacks = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: DocumentsScreen(onBackAtRoot: () => rootBacks++)),
    ));
    final search = find.byType(TextField).first;
    await tester.enterText(search, '25');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    expect(tester.widget<TextField>(search).controller!.text, '25');
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);
    expect(rootBacks, 0);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(rootBacks, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 350));
  });
}
