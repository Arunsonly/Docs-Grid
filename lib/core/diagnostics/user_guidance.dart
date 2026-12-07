/// Presentation-only guidance. Never expose provider exceptions, file paths,
/// SQL statements or internal implementation details in ordinary messages.
class UserGuidance {
  static String failure(String action, Object error) {
    final reason = error.toString().toLowerCase();
    if (reason.contains('permission') || reason.contains('access denied') ||
        reason.contains('eacces') || reason.contains('securityexception')) {
      return '$action Check the required permissions in Settings and try again.';
    }
    if (reason.contains('no space left') || reason.contains('enospc') ||
        reason.contains('not enough space') || reason.contains('insufficient storage')) {
      return '$action Free up some storage and try again.';
    }
    if (reason.contains('checksum') || reason.contains('corrupt') ||
        reason.contains('invalid zip') || reason.contains('integrity')) {
      return '$action The file could not be verified. Choose an undamaged copy and try again.';
    }
    if (reason.contains('not found') || reason.contains('no such file') ||
        reason.contains('enoent')) {
      return '$action Check that the file or folder is still available and try again.';
    }
    return '$action Please try again.';
  }

  static String progress(String message) {
    const known = <String, String>{
      'Saving preferences and database metadata…': 'Saving your library information and settings…',
      'Checking PDF contents for this backup…': 'Checking your PDF files…',
      'Verifying ZIP and checksums…': 'Checking that your backup is complete…',
      'Waiting for pending storage operations…': 'Finishing current file operations…',
      'Checking the existing DocsGrid restore destinations…': 'Checking where your files will be restored…',
      'Validating ZIP contents and PDF checksums…': 'Checking your backup files…',
      'Archive verified. Preparing restore preview…': 'Backup checked. Preparing your restore summary…',
      'Creating a verified safety checkpoint before applying restore…': 'Saving a safety backup before restoring…',
      'Preparing verified folders for restore…': 'Preparing your folders…',
      'Updating the DocsGrid database and document links…': 'Updating your library and reconnecting PDFs…',
    };
    final friendly = known[message];
    if (friendly != null) return friendly;
    if (message.startsWith('Checking PDF integrity: ')) {
      return message.replaceFirst('Checking PDF integrity:', 'Checking PDFs:');
    }
    if (message.startsWith('Restoring verified PDFs: ')) {
      return message.replaceFirst('Restoring verified PDFs:', 'Restoring PDFs:');
    }
    return 'Working on your library…';
  }
}
