import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/features/documents/data/duplicate_index.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Database db;
  late DuplicateIndex index;
  late Map<String, DuplicateStamp> stamps;
  late List<String> hashed;
  final digest = 'a' * 64;
  final otherDigest = 'b' * 64;
  Map<String,Object?> phone(String uri, {int size = 100}) => {
    'uri': uri, 'name': '$uri.pdf', 'sizeBytes': size,
    'folderPath': 'Internal/Download', 'lastModified': 100,
  };
  DuplicateStamp stamp(String id, {String revision = '1', String? hash, int size = 100}) =>
      DuplicateStamp(id, revision, size, digest: hash ?? digest);

  setUpAll(sqfliteFfiInit);
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT, storage_uri TEXT, size_bytes INTEGER, deleted_at TEXT)');
    await db.insert('documents', {'id':'g','name':'Grid PDF','storage_uri':'grid','size_bytes':100});
    await db.insert('documents', {'id':'trash','name':'Trash','storage_uri':'trash','size_bytes':100,'deleted_at':'yes'});
    hashed = [];
    stamps = {'grid':stamp('g'), 'phone-a':stamp('a'), 'phone-b':stamp('b'),
      'alias':stamp('g'), 'different':stamp('d',hash:otherDigest),
      'unique':stamp('u',size:999)};
    index = DuplicateIndex(database:AppDatabase.forTesting(() async => db),
      probe:(uri, hash) async {
        if (hash) hashed.add(uri);
        return stamps[uri] ?? (throw StateError('Unavailable'));
      });
  });
  tearDown(() => db.close());

  test('content matches only; physical aliases, trash and unique sizes excluded', () async {
    final result = await index.scan([
      phone('phone-a'), phone('phone-b'), phone('alias'), phone('different'),
      phone('unique',size:999), phone('phone-a'),
    ], cancelled:()=>false, yieldDelay:Duration.zero);
    expect(result.groups, hasLength(1));
    expect(result.groups.single.files.map((f)=>f.uri),
      unorderedEquals(['grid','phone-a','phone-b']));
    expect(result.groups.single.crossStorage,isTrue);
    expect(hashed, isNot(contains('unique')));
    expect(hashed,isNot(contains('trash')));
    final restored = await index.saved();
    expect(restored.groups.single.files,hasLength(3));
  });

  test('same revisions reuse hashes; changed content invalidates only its cache', () async {
    final entries = [phone('phone-a'), phone('phone-b')];
    await index.scan(entries,cancelled:()=>false,yieldDelay:Duration.zero);
    hashed.clear();
    await index.scan(entries,cancelled:()=>false,yieldDelay:Duration.zero);
    expect(hashed,isEmpty);
    stamps['phone-a'] = stamp('a',revision:'2',hash:otherDigest);
    final result = await index.scan(entries,cancelled:()=>false,yieldDelay:Duration.zero);
    expect(hashed,['phone-a']);
    expect(result.groups.single.files.map((f)=>f.uri),
      unorderedEquals(['grid','phone-b']));
  });

  test('interruption retains hash checkpoint without publishing incomplete groups', () async {
    final entries = [phone('phone-a'), phone('phone-b')];
    await index.scan(entries,cancelled:()=>hashed.isNotEmpty,yieldDelay:Duration.zero);
    expect((await index.saved()).completed,isFalse);
    expect(hashed,['grid']);
    hashed.clear();
    final result = await index.scan(entries,cancelled:()=>false,yieldDelay:Duration.zero);
    expect(hashed,unorderedEquals(['phone-a','phone-b']));
    expect(result.groups.single.files,hasLength(3));
  });

  test('fresh verification rejects changed, missing, trashed or aliased copies', () async {
    final result = await index.scan([phone('phone-a'),phone('phone-b')],
      cancelled:()=>false,yieldDelay:Duration.zero);
    final group = result.groups.single;
    final grid = group.files.firstWhere((f)=>f.grid);
    final target = group.files.firstWhere((f)=>f.uri=='phone-a');
    expect(await index.verifyPair(target,grid,digest),isTrue);
    stamps['phone-a'] = stamp('g');
    expect(await index.verifyPair(target,grid,digest),isFalse);
    stamps['phone-a'] = stamp('a',hash:otherDigest);
    expect(await index.verifyPair(target,grid,digest),isFalse);
    stamps['phone-a'] = stamp('a');
    await db.update('documents',{'deleted_at':'yes'},where:'id = ?',whereArgs:['g']);
    expect(await index.verifyPair(target,grid,digest),isFalse);
    await index.removeSavedCopy(group,target);
    expect((await index.saved()).groups.single.files,hasLength(2));
  });

  test('Phone-only duplicate group and unverified sources', () async {
    await db.delete('documents');
    final result = await index.scan([phone('phone-a'),phone('phone-b'),phone('missing')],
      cancelled:()=>false,yieldDelay:Duration.zero);
    expect(result.skipped,1);
    expect(result.groups.single.crossStorage,isFalse);
    expect(result.groups.single.files,hasLength(2));
  });
  test('explicit all-copy verification requires matching bytes and independent identities', () async {
    final result = await index.scan([phone('phone-a'),phone('phone-b')],
      cancelled:()=>false,yieldDelay:Duration.zero);
    final group = result.groups.single;
    expect(await index.verifyAllCopies(group),isTrue);
    final target = group.files.firstWhere((f)=>f.uri=='phone-a');
    expect(await index.verifyCopy(target,digest),isTrue);
    stamps['phone-a'] = stamp('g');
    expect(await index.verifyAllCopies(group),isFalse);
    stamps['phone-a'] = stamp('a',hash:otherDigest);
    expect(await index.verifyCopy(target,digest),isFalse);
    expect(await index.verifyAllCopies(group),isFalse);
    stamps['phone-a'] = stamp('a');
    await db.update('documents',{'deleted_at':'yes'},where:'id = ?',whereArgs:['g']);
    expect(await index.verifyAllCopies(group),isFalse);
  });

}
