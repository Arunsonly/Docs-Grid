import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart' show XFile;

/// Only the OS chooser is replaced. Production import, hashing, file copying,
/// SQLite transactions, rollback, and widget callbacks execute unchanged.
final class AuditPickedFile extends PlatformFile {
  AuditPickedFile.local(File file, this.name)
      : uri = file.uri, _data = null;
  AuditPickedFile.stream(this.name, List<int> bytes)
      : uri = Uri.parse('content://coverage-fixture/picked'),
        _data = Uint8List.fromList(bytes);

  @override
  final String name;
  @override
  final Uri uri;
  final Uint8List? _data;

  @override
  XFile get xFile => _data == null
      ? XFile(uri.toFilePath(), name: name)
      : XFile.fromData(_data, name: name);

  @override
  int? lengthSync() => _data?.length;
  @override
  Future<int?> length() async => _data?.length ?? await File.fromUri(uri).length();
  @override
  Future<Uint8List> readAsBytes() async => _data ?? await File.fromUri(uri).readAsBytes();
  @override
  Stream<Uint8List> readAsByteStream() => _data != null
      ? Stream<Uint8List>.value(_data)
      : File.fromUri(uri).openRead().map(Uint8List.fromList);
}

class AuditFilePicker extends FilePickerPlatform {
  AuditFilePicker(this.files);
  final List<PlatformFile> files;
  final requests = <List<String>>[];
  final types = <FileType>[];
  Object? error;

  List<PlatformFile> _pick(FileType type, List<String>? extensions) {
    types.add(type);
    requests.add(List<String>.of(extensions ?? const <String>[]));
    final failure = error;
    if (failure != null) {
      throw failure;
    }
    return List<PlatformFile>.of(files);
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle, String? initialDirectory,
    FileType type = FileType.any, List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading, int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final result = _pick(type, allowedExtensions);
    return result.isEmpty ? null : result.first;
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle, String? initialDirectory,
    FileType type = FileType.any, List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading, int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => _pick(type, allowedExtensions);

  static AuditFilePicker install(List<PlatformFile> files) {
    final previous = FilePickerPlatform.instance;
    final picker = AuditFilePicker(files);
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = previous);
    return picker;
  }
}
