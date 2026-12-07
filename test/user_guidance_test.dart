import 'package:docs_grid/core/diagnostics/user_guidance.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('actionable guidance hides technical error and private paths', () {
    expect(UserGuidance.failure('Could not open PDF.',
      Exception('EACCES /storage/emulated/0/private.pdf')),
      'Could not open PDF. Check the required permissions in Settings and try again.');
    expect(UserGuidance.failure('Could not save backup.', Exception('ENOSPC')),
      contains('Free up some storage'));
    expect(UserGuidance.failure('Could not restore.', Exception('checksum mismatch')),
      contains('undamaged copy'));
    expect(UserGuidance.failure('Could not load.', Exception('SQLite internal error')),
      'Could not load. Please try again.');
  });
  test('backup and restore stages explain user-visible actions', () {
    expect(UserGuidance.progress('Verifying ZIP and checksums…'),
      'Checking that your backup is complete…');
    expect(UserGuidance.progress('Checking PDF integrity: 2 of 8'),
      'Checking PDFs: 2 of 8');
    expect(UserGuidance.progress('unrecognized internal stage'),
      'Working on your library…');
  });
}
