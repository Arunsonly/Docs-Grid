import 'dart:io';

import 'package:docs_grid/core/backup/backup_automation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Backup status persistence', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('missing, malformed and non-map status never reports success', () async {
      expect(await BackupAutomation.readStatus(full: false), {'status': 'not_run'});
      expect(await BackupAutomation.readStatus(full: true), {'status': 'not_run'});
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('docsgrid_backup_daily_status_v1', '{invalid');
      await prefs.setString('docsgrid_backup_weekly_status_v1', '[]');
      expect(await BackupAutomation.readStatus(full: false), {'status': 'unknown'});
      expect(await BackupAutomation.readStatus(full: true), {'status': 'unknown'});
    });

    test('verified manual database archive updates only daily status and preserves bytes', () async {
      final dir = await Directory.systemTemp.createTemp('docsgrid_backup_status_');
      addTearDown(() => dir.delete(recursive: true));
      final archive = File('${dir.path}/database.zip');
      await archive.writeAsBytes([1, 2, 3, 4, 5]);
      final completed = DateTime.utc(2026, 11, 24, 8);
      await BackupAutomation.recordManualDatabaseBackup(archive, completed);
      final status = await BackupAutomation.readStatus(full: false);
      expect(status, {
        'status': 'success',
        'attemptedAtUtc': completed.toIso8601String(),
        'completedAtUtc': completed.toIso8601String(),
        'archiveName': 'database.zip',
        'archiveBytes': 5,
      });
      expect(await BackupAutomation.readStatus(full: true), {'status': 'not_run'});
      expect(await archive.readAsBytes(), [1, 2, 3, 4, 5]);
      expect(BackupAutomation.isBackupDue(status: status,
          now: completed.add(const Duration(hours: 23)),
          interval: const Duration(hours: 24),
          retryCooldown: const Duration(hours: 6)), isFalse);
    });

    test('missing manual archive cannot overwrite the successful status', () async {
      final prefs = await SharedPreferences.getInstance();
      const saved = '{"status":"success","archiveName":"previous.zip"}';
      await prefs.setString('docsgrid_backup_daily_status_v1', saved);
      final dir = await Directory.systemTemp.createTemp('docsgrid_missing_backup_');
      addTearDown(() => dir.delete(recursive: true));
      await expectLater(BackupAutomation.recordManualDatabaseBackup(
          File('${dir.path}/missing.zip'), DateTime.utc(2026, 11, 24)),
          throwsA(isA<FileSystemException>()));
      expect(prefs.getString('docsgrid_backup_daily_status_v1'), saved);
    });
  });
  group('BackupAutomation.isBackupDue', () {
    final now = DateTime.utc(2026, 11, 11, 12);

    test('first run is due', () {
      expect(
        BackupAutomation.isBackupDue(
          status: const {'status': 'not_run'},
          now: now,
          interval: const Duration(days: 1),
          retryCooldown: const Duration(hours: 6),
        ),
        isTrue,
      );
    });

    test('successful daily backup is not repeated before its interval', () {
      expect(
        BackupAutomation.isBackupDue(
          status: const {
            'status': 'success',
            'completedAtUtc': '2026-11-11T08:00:00.000Z',
          },
          now: now,
          interval: const Duration(hours: 24),
          retryCooldown: const Duration(hours: 6),
        ),
        isFalse,
      );
    });

    test('failed weekly backup respects its retry cooldown', () {
      expect(
        BackupAutomation.isBackupDue(
          status: const {
            'status': 'failed',
            'attemptedAtUtc': '2026-11-11T06:00:00.000Z',
          },
          now: now,
          interval: const Duration(days: 7),
          retryCooldown: const Duration(hours: 24),
        ),
        isFalse,
      );
    });

    test('failed weekly backup becomes due again after retry cooldown', () {
      expect(
        BackupAutomation.isBackupDue(
          status: const {
            'status': 'failed',
            'attemptedAtUtc': '2026-11-10T00:00:00.000Z',
          },
          now: now,
          interval: const Duration(days: 7),
          retryCooldown: const Duration(hours: 24),
        ),
        isTrue,
      );
    });

    test('expired successful weekly backup is due', () {
      expect(
        BackupAutomation.isBackupDue(
          status: const {
            'status': 'success',
            'completedAtUtc': '2026-11-03T12:00:00.000Z',
          },
          now: now,
          interval: const Duration(days: 7),
          retryCooldown: const Duration(hours: 24),
        ),
        isTrue,
      );
    });
  });
}
