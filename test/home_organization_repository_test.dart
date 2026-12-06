import 'package:docs_grid/core/database/app_database.dart';
import 'package:docs_grid/core/database/document_defaults.dart';
import 'package:docs_grid/features/documents/data/home_organization_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Database db;
  late HomeOrganizationRepository repository;
  setUpAll(sqfliteFfiInit);
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute('CREATE TABLE categories (id TEXT, name TEXT)');
    await db.execute('CREATE TABLE tags (id TEXT, name TEXT)');
    await db.execute('CREATE TABLE settings (key TEXT, value_json TEXT)');
    await db.execute('CREATE TABLE smart_collections (id TEXT, name TEXT)');
    await db.execute('CREATE TABLE documents (id TEXT PRIMARY KEY, name TEXT, size_bytes INTEGER, storage_uri TEXT, sha256 TEXT, category_id TEXT, deleted_at TEXT)');
    await db.execute('CREATE TABLE document_tags (document_id TEXT, tag_id TEXT)');
    await db.insert('categories', {'id':'insurance', 'name':'Insurance'});
    await db.insert('tags', {'id':'pending', 'name':'Pending'});
    repository = HomeOrganizationRepository(
        database: AppDatabase.forTesting(() async => db));
  });
  tearDown(() => db.close());

  Future<void> add(String id, {String? category = 'insurance',
      bool tag = true, bool trashed = false, bool missing = false}) async {
    await db.insert('documents', {
      'id':id, 'name':'PDF $id', 'size_bytes':20,
      'storage_uri':missing ? '' : 'file:///example/$id.pdf',
      'category_id':category, 'deleted_at':trashed ? 'deleted' : null,
    });
    if (tag) await db.insert('document_tags', {'document_id':id, 'tag_id':'pending'});
  }

  test('category and tag previews are exact, bounded and ignore recycled rows', () async {
    for (var i=0; i<200; i++) {
      await add('a${i.toString().padLeft(3, '0')}');
    }
    await add('000-trash', trashed:true);
    await add('000-missing', missing:true);
    await add('000-other', category:'other', tag:false);
    final category = await repository.preview(OrganizationSection.categories,
      const OrganizationGroup('insurance', 'Insurance'));
    final tags = await repository.preview(OrganizationSection.tags,
      const OrganizationGroup('pending', 'Pending'));
    expect(category.length, HomeOrganizationRepository.previewLimit);
    expect(tags.map((x)=>x.id), category.map((x)=>x.id));
    expect(category.every((x)=>x.id.startsWith('a')), isTrue);
    expect(category.map((x)=>x.id).toSet().length, category.length);
    expect((await repository.groups(OrganizationSection.tags)).map((x)=>x.id),
      ['', 'pending']);
  });

  test('manual and hybrid previews preserve rule exceptions across pages', () async {
    for (var i=0; i<220; i++) {
      await add('a${i.toString().padLeft(3,'0')}', category:'other');
    }
    await add('z1');
    await add('z2');
    await add('z3', trashed:true);
    final manual = await repository.preview(OrganizationSection.collections,
      const OrganizationGroup('manual','Manual', collection:{
        'selection_mode':'manual_v2', 'included_ids_json':'["z2","z3"]',
      }));
    expect(manual.map((x)=>x.id), ['z2']);
    final hybrid = await repository.preview(OrganizationSection.collections,
      const OrganizationGroup('hybrid','Hybrid', collection:{
        'selection_mode':'hybrid_v2', 'category_id':'insurance',
        'included_ids_json':'["a219"]', 'excluded_ids_json':'["z1"]',
      }));
    expect(hybrid.map((x)=>x.id), ['a219','z2']);
  });

  test('hidden built-ins stay hidden and existing custom definitions are exposed', () async {
    await db.insert('smart_collections', {'id':'custom','name':'My PDFs'});
    await db.insert('settings', {'key':DocumentDefaults.hiddenKey,
      'value_json':'["builtin-collection-untagged"]'});
    final groups = await repository.groups(OrganizationSection.collections);
    expect(groups.any((g)=>g.id=='builtin-collection-untagged'), isFalse);
    expect(groups.any((g)=>g.id=='custom'), isTrue);
  });

  test('All smart collections deduplicates across visible definitions and paginates', () async {
    await add('one', category:null);
    await add('two', category:null, tag:false);
    await add('three', trashed:true, category:null);
    await add('four', missing:true, category:null);
    final groups = await repository.groups(OrganizationSection.collections);
    expect(groups.first.id, '');
    final pending = groups.firstWhere((g) => g.name == 'Pending Work');
    expect(pending.count, 1);
    expect((await repository.preview(OrganizationSection.collections, pending)).single.id, 'one');
    final first = await repository.page(OrganizationSection.collections, groups.first, limit:1);
    final second = await repository.page(OrganizationSection.collections, groups.first, after:first.last, limit:1);
    expect([...first,...second].map((p)=>p.id).toSet(), {'one','two'});
    expect(await repository.page(OrganizationSection.collections, groups.first, after:second.last, limit:1), isEmpty);
    expect(await repository.count(OrganizationSection.collections, groups.first), 2);
    expect((await repository.page(OrganizationSection.collections, groups.first, search:'two')).single.id, 'two');
  });

  test('folder results are not limited to twelve Home previews', () async {
    for (var i=0; i<125; i++) {
      await add('p${i.toString().padLeft(3,'0')}');
    }
    final group = (await repository.groups(OrganizationSection.categories)).last;
    expect(group.count,125);
    final first = await repository.page(OrganizationSection.categories, group);
    final second = await repository.page(OrganizationSection.categories, group, after:first.last);
    final third = await repository.page(OrganizationSection.categories, group, after:second.last);
    expect([first.length,second.length,third.length],[60,60,5]);
    expect([...first,...second,...third].map((p)=>p.id).toSet().length,125);
  });
}
