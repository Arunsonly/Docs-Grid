// Connect to a profile build on a dedicated physical test device via the
// authenticated loopback VM service URL printed by flutter run --profile.
// No heap contents or object values are collected; only post-GC aggregates.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:crypto/crypto.dart';
import 'package:vm_service/vm_service_io.dart';

Future<void> main(List<String> args) async {
  if (args.length != 6 || args[5] != '--authorized-physical-profile-device') {
    stderr.writeln('Usage: dart run scripts/physical_dart_heap.dart <local VM service websocket URL> <report.json> <android|ios> <profile artifact file> <commit SHA> --authorized-physical-profile-device');
    exitCode=2;
    return;
  }
  final uri=Uri.parse(args[0]);
  if (uri.scheme!='ws' || !['127.0.0.1','localhost','::1'].contains(uri.host)
      || !uri.path.endsWith('/ws') || uri.pathSegments.length<2) {
    throw ArgumentError('Authenticated loopback websocket URL required');
  }
  final out=File(args[1]);
  final platform=args[2];
  final artifact=File(args[3]);
  final commit=args[4];
  if(!['android','ios'].contains(platform) || !await artifact.exists() ||
      !RegExp(r'^[a-f0-9]{40}
  final service=await vmServiceConnectUri(uri.toString());
  final samples=<Map<String,Object?>>[];
  final report=<String,Object?>{
    'platform':platform,'profile_artifact_sha256':artifactHash,'commit':commit,
    'status':'incomplete','scope':'physical profile build Dart post-GC retained heap; native heap and release mode separate',
    'samples':samples,'threshold_bytes':16*1024*1024,
  };
  try {
    final vm=await service.getVM();
    final isolates=(vm.isolates ?? []).where((i)=>i.name=='main').toList();
    if(isolates.length!=1 || isolates.single.id==null) {
      throw StateError('Unique main Dart isolate required');
    }
    final id=isolates.single.id!;
    Future<void> measure(int cycle) async {
      final profile=await service.getAllocationProfile(id,gc:true);
      final usage=profile.memoryUsage?.heapUsage;
      final gc=profile.dateLastServiceGC;
      if(usage==null || usage<=0 || gc==null || gc<=0) {
        throw StateError('Missing post-GC heap measurement or GC marker');
      }
      if(samples.isNotEmpty && samples.last['gc']==gc) {
        throw StateError('No new service GC evidence');
      }
      samples.add({'cycle':cycle,'heap_bytes':usage,'gc':gc,
        'external_bytes':profile.memoryUsage?.externalUsage});
      stderr.writeln('Cycle $cycle: $usage retained Dart heap bytes');
    }
    stderr.writeln('Warm up by completing three identical fixture workflows and return to Home. Press Enter.');
    if(stdin.readLineSync()==null) throw StateError('Operator input closed');
    await measure(0);
    final clock=Stopwatch()..start();
    for(var cycle=1;cycle<=10;cycle++) {
      stderr.writeln('Complete the same fixture navigation, profile editor, PDF preview and backup workflow; return to Home; then press Enter ($cycle/10).');
      if(stdin.readLineSync()==null) throw StateError('Operator input closed');
      await measure(cycle);
    }
    if(clock.elapsed.inMinutes<30) throw StateError('Physical endurance observation must last at least 30 minutes');
    final heaps=samples.map((s)=>s['heap_bytes'] as int).toList();
    final growth=heaps.last-heaps.first;
    report['duration_seconds']=clock.elapsed.inSeconds;
    report['retained_growth_bytes']=growth;
    report['peak_bytes']=heaps.reduce(math.max);
    if(growth>16*1024*1024) throw StateError('Retained Dart heap growth exceeds initial 16 MiB budget');
    report['status']='passed';
  } catch(error) {
    report['status']='failed';
    // Do not emit VM service URLs (which carry authentication tokens).
    report['error_type']=error.runtimeType.toString();
    exitCode=1;
  } finally {
    await out.parent.create(recursive:true);
    await out.writeAsString(const JsonEncoder.withIndent('  ').convert(report)+'\n');
    await service.dispose();
  }
}
).hasMatch(commit)) {
    throw ArgumentError('Physical platform, profile artifact and commit required');
  }
  final artifactHash=(await sha256.bind(artifact.openRead()).first).toString();
  final service=await vmServiceConnectUri(uri.toString());
  final samples=<Map<String,Object?>>[];
  final report=<String,Object?>{
    'status':'incomplete','scope':'physical profile build Dart post-GC retained heap; native heap and release mode separate',
    'samples':samples,'threshold_bytes':16*1024*1024,
  };
  try {
    final vm=await service.getVM();
    final isolates=(vm.isolates ?? []).where((i)=>i.name=='main').toList();
    if(isolates.length!=1 || isolates.single.id==null) {
      throw StateError('Unique main Dart isolate required');
    }
    final id=isolates.single.id!;
    Future<void> measure(int cycle) async {
      final profile=await service.getAllocationProfile(id,gc:true);
      final usage=profile.memoryUsage?.heapUsage;
      final gc=profile.dateLastServiceGC;
      if(usage==null || usage<=0 || gc==null || gc<=0) {
        throw StateError('Missing post-GC heap measurement or GC marker');
      }
      if(samples.isNotEmpty && samples.last['gc']==gc) {
        throw StateError('No new service GC evidence');
      }
      samples.add({'cycle':cycle,'heap_bytes':usage,'gc':gc,
        'external_bytes':profile.memoryUsage?.externalUsage});
      stderr.writeln('Cycle $cycle: $usage retained Dart heap bytes');
    }
    stderr.writeln('Warm up by completing three identical fixture workflows and return to Home. Press Enter.');
    if(stdin.readLineSync()==null) throw StateError('Operator input closed');
    await measure(0);
    final clock=Stopwatch()..start();
    for(var cycle=1;cycle<=10;cycle++) {
      stderr.writeln('Complete the same fixture navigation, profile editor, PDF preview and backup workflow; return to Home; then press Enter ($cycle/10).');
      if(stdin.readLineSync()==null) throw StateError('Operator input closed');
      await measure(cycle);
    }
    if(clock.elapsed.inMinutes<30) throw StateError('Physical endurance observation must last at least 30 minutes');
    final heaps=samples.map((s)=>s['heap_bytes'] as int).toList();
    final growth=heaps.last-heaps.first;
    report['duration_seconds']=clock.elapsed.inSeconds;
    report['retained_growth_bytes']=growth;
    report['peak_bytes']=heaps.reduce(math.max);
    if(growth>16*1024*1024) throw StateError('Retained Dart heap growth exceeds initial 16 MiB budget');
    report['status']='passed';
  } catch(error) {
    report['status']='failed';
    // Do not emit VM service URLs (which carry authentication tokens).
    report['error_type']=error.runtimeType.toString();
    exitCode=1;
  } finally {
    await out.parent.create(recursive:true);
    await out.writeAsString(const JsonEncoder.withIndent('  ').convert(report)+'\n');
    await service.dispose();
  }
}
