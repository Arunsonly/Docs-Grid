import 'dart:io';
import 'dart:convert';
import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';

final inventory = [];
class Probe extends RecursiveAstVisitor<void> {
  final String path;
  final int Function(int) line;
  final edits = <int,String>{};
  Probe(this.path,this.line);
  @override
  void visitNamedExpression(NamedExpression node) {
    final k=node.name.label.name;
    if (k.startsWith('on')) {
      final id='$path:${line(node.offset)}:$k';
      final e=node.expression;
      final call=node.parent?.parent;
      inventory.add([id,e.toSource(),call?.beginToken.lexeme,call?.toSource().split('').take(400).join()]);
      if (['onTap','onPressed','onLongPress','onDeleted','onChanged','onSelected','onSubmitted','onDestinationSelected'].contains(k)) {
        final block=e is FunctionExpression ? e.body : null;
        if(e.toSource()=="_toggleDocumentView"){
          // This unique tear-off is measured at the method entry to retain source contracts.
          final marker="Future<void> _toggleDocumentView() async {";
          final source=File(path).readAsStringSync();
          if(marker.allMatches(source).length!=1) throw StateError(id);
          edits[source.indexOf(marker)+marker.length]="print('ABC@$id');";
        } else if(block is BlockFunctionBody){
          edits[block.block.leftBracket.end]="print('ABC@$id');";
        } else {
        final fn=['onTap','onPressed','onLongPress','onDeleted'].contains(k)||e.toSource().startsWith('()')?'_abcTap':'_abcValue';
        edits[e.offset]="$fn('$id', ";
        edits[e.end]=['GridFolderPickerField','_dashboardStorageMetric'].contains(call?.beginToken.lexeme)?')!':')';
        }
      }
    }
    super.visitNamedExpression(node);
  }
}
void main(){
  for(final file in Directory('lib').listSync(recursive:true).whereType<File>().where((f)=>f.path.endsWith('.dart'))){
    var s=file.readAsStringSync();
    final unit=parseString(content:s,throwIfDiagnostics:false);
    final v=Probe(file.path,(n)=>unit.lineInfo.getLocation(n).lineNumber);
    unit.unit.accept(v);
    if(v.edits.isEmpty) continue;
    for(final p in v.edits.keys.toList()..sort((a,b)=>b.compareTo(a))){
      s=s.replaceRange(p,p,v.edits[p]!);
    }
    file.writeAsStringSync(s+r"""
void Function()? _abcTap(String id,void Function()? f)=>f==null?null:(){print('ABC@$id');f();};
void Function(T)? _abcValue<T>(String id,void Function(T)? f)=>f==null?null:(v){print('ABC@$id');f(v);};
""");
  }
  File('evidence/inventory.json').writeAsStringSync(jsonEncode(inventory));
}
