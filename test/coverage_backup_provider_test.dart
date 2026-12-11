import 'dart:io';

import 'package:docs_grid/features/tools/backup_chain.dart';
import 'package:docs_grid/features/tools/document_tools_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'backup_chain_test.dart' show makeArchive;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const storage = MethodChannel('docsgrid/storage');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory temp;
  late Directory source;
  late Directory staging;
  late DocumentToolsService service;
  final copied = <String>[];
  const root = 'content://fixture/old-chain';
  String? failCopy;
  List<Map<String, Object?>> entries = [];

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('docsgrid_provider_chain_');
    source = await Directory(p.join(temp.path, 'source')).create();
    staging = await Directory(p.join(temp.path, 'staging')).create();
    service = DocumentToolsService();
    copied.clear();
    entries = [];
    failCopy = null;
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getTemporaryDirectory') return staging.path;
      throw MissingPluginException(call.method);
    });
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = Map<String, Object?>.from(call.arguments as Map);
      if (call.method == 'listDirectory') {
        expect(args['uri'], root);
        return entries;
      }
      if (call.method == 'copyStorageFileToPath') {
        final uri = args['sourceUri'] as String;
        final name = uri.split('/').last;
        copied.add(name);
        if (failCopy == name) return false;
        final destination = args['destinationPath'] as String;
        expect(p.isWithin(staging.path, destination), isTrue);
        await File(p.join(source.path, name)).copy(destination);
        return true;
      }
      throw MissingPluginException(call.method);
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(storage, null);
    messenger.setMockMethodCallHandler(paths, null);
    await temp.delete(recursive: true);
  });

  Future<List<File>> makeChain() async {
    final full = await makeArchive(source, 'A001', 'A001',
        parent: null, documents: ['one'], payloadDocuments: ['one']);
    final incremental = await makeArchive(source, 'A001', 'I001',
        parent: 'A001', documents: ['one', 'two'], payloadDocuments: ['two']);
    entries = [
      for (final f in [incremental, full])
        {'name': p.basename(f.path), 'uri': '$root/${p.basename(f.path)}', 'isDirectory': false},
    ];
    return [full, incremental];
  }

  test('external legacy chain stages all parents and verifies their identity without changing sources', () async {
    final originals = await makeChain();
    final before = await Future.wait(originals.map((f) => f.readAsBytes()));
    final staged = await service.stageSelectedBackupChain(root);
    expect(p.basename(staged.path), 'I001.zip');
    expect((await BackupChain.verified(staged.parent)).map((f) => p.basename(f.path)),
        ['A001.zip', 'I001.zip']);
    expect(copied.toSet(), {'A001.zip', 'I001.zip'});
    expect(await Future.wait(originals.map((f) => f.readAsBytes())), before);
    expect(await staged.readAsBytes(), before.last);
  });

  test('external chain copy failure removes partial private staging but retains source ZIPs', () async {
    final originals = await makeChain();
    entries = entries.reversed.toList();
    final before = await Future.wait(originals.map((f) => f.readAsBytes()));
    failCopy = 'I001.zip';
    await expectLater(service.stageSelectedBackupChain(root), throwsStateError);
    expect(copied, ['A001.zip', 'I001.zip']);
    expect(await staging.list().toList(), isEmpty);
    expect(await Future.wait(originals.map((f) => f.readAsBytes())), before);
  });

  test('invalid or ambiguous external chain never applies or retains partial staging', () async {
    final originals = await makeChain();
    final before = await Future.wait(originals.map((f) => f.readAsBytes()));
    final originalEntries = List<Map<String, Object?>>.of(entries);
    entries = [originalEntries.first];
    await expectLater(service.stageSelectedBackupChain(root), throwsStateError);
    expect(copied, isEmpty);
    entries = [...originalEntries, {'name': 'A002.zip', 'uri': '$root/A002.zip', 'isDirectory': false}];
    await expectLater(service.stageSelectedBackupChain(root), throwsStateError);
    expect(copied, isEmpty);
    entries = [...originalEntries, {'name': 'unrelated.txt', 'uri': '$root/unrelated.txt', 'isDirectory': false}];
    await expectLater(service.stageSelectedBackupChain(root), throwsStateError);
    expect(await staging.list().toList(), isEmpty);
    expect(await Future.wait(originals.map((f) => f.readAsBytes())), before);
    await expectLater(service.stageSelectedBackupChain('/ungranted/path'), throwsArgumentError);
  });

  test('external chain containing subdirectories fails closed and deletes only staging', () async {
    final originals = await makeChain();
    final before = await Future.wait(originals.map((f) => f.readAsBytes()));
    entries = [...entries, {'name': 'unexpected', 'uri': '$root/unexpected', 'isDirectory': true}];
    await expectLater(service.stageSelectedBackupChain(root), throwsStateError);
    expect(await staging.list().toList(), isEmpty);
    expect(await Future.wait(originals.map((f) => f.readAsBytes())), before);
  });
}
