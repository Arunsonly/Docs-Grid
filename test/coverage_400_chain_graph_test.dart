import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:docs_grid/features/tools/backup_chain.dart';
import 'package:docs_grid/features/tools/backup_folder_graph_validator.dart';
import 'package:flutter_test/flutter_test.dart';

import 'backup_chain_test.dart' as fixture;

Future<void> modifyManifest(File file, void Function(Map<String,dynamic>) change) async {
  final archive = ZipDecoder().decodeBytes(await file.readAsBytes());
  final data = jsonDecode(utf8.decode(archive.findFile('manifest.json')!.content as List<int>)) as Map<String,dynamic>;
  change(data);
  final rebuilt = Archive();
  for (final entry in archive.files) {
    if (entry.name != 'manifest.json') rebuilt.addFile(entry);
  }
  final bytes = utf8.encode(jsonEncode(data));
  rebuilt.addFile(ArchiveFile('manifest.json', bytes.length, bytes));
  await file.writeAsBytes(ZipEncoder().encode(rebuilt), flush:true);
}

void main() {
  late Directory root;
  late Directory series;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('docsgrid_chain_matrix_');
    series = Directory('${root.path}/A001');
  });
  tearDown(() async {
    await root.delete(recursive:true);
  });
  Future<(File,File)> makeSeries() async {
    final base = await fixture.makeArchive(series,'A001','A001',
        parent:null,documents:['one'],payloadDocuments:['one']);
    final inc = await fixture.makeArchive(series,'A001','I001',
        parent:'A001',documents:['one','two'],payloadDocuments:['two']);
    return (base,inc);
  }
  test('Legacy series rejects wrong series without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['seriesId'] = 'A002'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects wrong member name without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['backupName'] = 'I002'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects wrong incremental type without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['backupType'] = 'full'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects wrong parent name without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['parentName'] = 'I000'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects wrong parent UUID without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['parentBackupId'] = 'different'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects blank backup UUID without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['backupId'] = ''; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects missing fingerprint ledger without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m.remove('documentFingerprints'); });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects missing fingerprint identity without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['documentFingerprints'] as List).first.remove('id'); });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects invalid fingerprint hash without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['documentFingerprints'] as List).first['sha256'] = 'bad'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects duplicate fingerprint identity without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { final list = m['documentFingerprints'] as List; list.add(list.first); });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.verified(series), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects non-list payload manifest without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['files'] = {}; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects non-list metadata manifest without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { m['metadataFiles'] = {}; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects non-map payload record without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['files'] as List)[0] = 'bad'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects duplicate payload identity without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { final list = m['files'] as List; list.add(list.first); });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects unsafe payload entry without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['files'] as List).first['entry'] = 'outside.pdf'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects missing payload entry without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['files'] as List).first['entry'] = 'pdfs/absent.pdf'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects wrong payload SHA256 without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['files'] as List).first['sha256'] = List.filled(64,'0').join(); });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects invalid metadata record without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['metadataFiles'] as List)[0] = 'bad'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects unsafe metadata entry without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['metadataFiles'] as List).first['entry'] = 'outside/file.json'; });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Legacy series rejects wrong metadata SHA256 without touching source ZIPs', () async {
    final (base, inc) = await makeSeries();
    await modifyManifest(inc, (m) { (m['metadataFiles'] as List).first['sha256'] = List.filled(64,'0').join(); });
    final a = await base.readAsBytes();
    final b = await inc.readAsBytes();
    await expectLater(BackupChain.compose(inc, root), throwsStateError);
    expect(await base.readAsBytes(), a);
    expect(await inc.readAsBytes(), b);
    expect(root.listSync().whereType<Directory>().where((d) => d.path.contains('docsgrid_chain_restore_')), isEmpty);
  });

  test('Folder restore order: empty', () {
    final rows = <Map<String,Object?>>[];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: one root', () {
    final rows = <Map<String,Object?>>[{'id':'r','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: child precedes parent', () {
    final rows = <Map<String,Object?>>[{'id':'c','parent_id':'r'},{'id':'r','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: two independent roots', () {
    final rows = <Map<String,Object?>>[{'id':'b','parent_id':null},{'id':'a','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: deep chain reversed', () {
    final rows = <Map<String,Object?>>[{'id':'d','parent_id':'c'},{'id':'c','parent_id':'b'},{'id':'b','parent_id':'a'},{'id':'a','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: siblings before parent', () {
    final rows = <Map<String,Object?>>[{'id':'c','parent_id':'a'},{'id':'b','parent_id':'a'},{'id':'a','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: mixed roots and grandchildren', () {
    final rows = <Map<String,Object?>>[{'id':'d','parent_id':'b'},{'id':'b','parent_id':'a'},{'id':'z','parent_id':null},{'id':'a','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: separate subtrees interleaved', () {
    final rows = <Map<String,Object?>>[{'id':'x','parent_id':'a'},{'id':'y','parent_id':'b'},{'id':'a','parent_id':null},{'id':'b','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: two sibling levels', () {
    final rows = <Map<String,Object?>>[{'id':'d','parent_id':'b'},{'id':'c','parent_id':'a'},{'id':'b','parent_id':'a'},{'id':'a','parent_id':null},{'id':'e','parent_id':'c'}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore order: deep 30-level hierarchy', () {
    final rows = <Map<String,Object?>>[{'id':'f29','parent_id':'f28'},{'id':'f28','parent_id':'f27'},{'id':'f27','parent_id':'f26'},{'id':'f26','parent_id':'f25'},{'id':'f25','parent_id':'f24'},{'id':'f24','parent_id':'f23'},{'id':'f23','parent_id':'f22'},{'id':'f22','parent_id':'f21'},{'id':'f21','parent_id':'f20'},{'id':'f20','parent_id':'f19'},{'id':'f19','parent_id':'f18'},{'id':'f18','parent_id':'f17'},{'id':'f17','parent_id':'f16'},{'id':'f16','parent_id':'f15'},{'id':'f15','parent_id':'f14'},{'id':'f14','parent_id':'f13'},{'id':'f13','parent_id':'f12'},{'id':'f12','parent_id':'f11'},{'id':'f11','parent_id':'f10'},{'id':'f10','parent_id':'f9'},{'id':'f9','parent_id':'f8'},{'id':'f8','parent_id':'f7'},{'id':'f7','parent_id':'f6'},{'id':'f6','parent_id':'f5'},{'id':'f5','parent_id':'f4'},{'id':'f4','parent_id':'f3'},{'id':'f3','parent_id':'f2'},{'id':'f2','parent_id':'f1'},{'id':'f1','parent_id':'f0'},{'id':'f0','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    final ordered = BackupFolderGraphValidator.parentFirst(rows);
    final reverse = BackupFolderGraphValidator.childFirst(rows);
    expect(ordered.map((r) => r['id']).toSet(), rows.map((r) => r['id']).toSet());
    expect(ordered.length, rows.length);
    for (final row in ordered) {
      final parent = row['parent_id'];
      if (parent != null) {
        expect(ordered.indexWhere((r) => r['id'] == parent), lessThan(ordered.indexOf(row)));
      }
    }
    expect(reverse, ordered.reversed.toList());
    expect(rows,before);
  });

  test('Folder restore rejects null folder id', () {
    final rows = <Map<String,Object?>>[{'id':null,'parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects numeric id', () {
    final rows = <Map<String,Object?>>[{'id':42,'parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects empty id', () {
    final rows = <Map<String,Object?>>[{'id':'','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects blank id', () {
    final rows = <Map<String,Object?>>[{'id':'  ','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects duplicate ID', () {
    final rows = <Map<String,Object?>>[{'id':'a','parent_id':null},{'id':'a','parent_id':null}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects missing parent', () {
    final rows = <Map<String,Object?>>[{'id':'a','parent_id':'missing'}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects numeric parent', () {
    final rows = <Map<String,Object?>>[{'id':'a','parent_id':42}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects self cycle', () {
    final rows = <Map<String,Object?>>[{'id':'a','parent_id':'a'}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects two-node cycle', () {
    final rows = <Map<String,Object?>>[{'id':'a','parent_id':'b'},{'id':'b','parent_id':'a'}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });

  test('Folder restore rejects cycle after valid root', () {
    final rows = <Map<String,Object?>>[{'id':'r','parent_id':null},{'id':'a','parent_id':'b'},{'id':'b','parent_id':'c'},{'id':'c','parent_id':'a'}];
    final before = rows.map((r) => Map<String,Object?>.from(r)).toList();
    expect(() => BackupFolderGraphValidator.validate(rows), throwsStateError);
    expect(() => BackupFolderGraphValidator.parentFirst(rows), throwsStateError);
    expect(rows,before);
  });
}
