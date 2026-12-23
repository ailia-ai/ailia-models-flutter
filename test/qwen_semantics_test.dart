import 'package:ailia_models_flutter/model_catalog.dart';
import 'package:ailia_models_flutter/screens/demo/demo_session.dart';
import 'package:ailia_models_flutter/screens/demo/qwen_stream_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Qwen keeps the text field semantics node across playback', (
    tester,
  ) async {
    final model = modelCatalog.singleWhere((m) => m.id == 'qwen3-tts');
    await tester.pumpWidget(MaterialApp(home: QwenStreamPage(model)));
    final session = tester
        .widget<DemoPageScaffold>(find.byType(DemoPageScaffold))
        .session;
    final field = find.byType(TextField);
    await tester.enterText(field, '入力した文章を残します。');
    await tester.pump();
    final editable = find.byType(EditableText);
    final node = tester.getSemantics(editable).id;
    for (var i = 0; i < 2; i++) {
      session.processing = true;
      session.setStatus('モデルを準備中');
      await tester.pump();
      expect(tester.getSemantics(editable).id, node);
      final display = tester.widget<TextField>(field);
      expect(display.readOnly, isTrue);
      session.clearStatus();
      display.controller!.text = '入力した文章';
      await tester.pump();
      expect(tester.getSemantics(editable).value, '入力した文章');
      await tester.ensureVisible(find.text('Stop'));
      await tester.tap(find.text('Stop'));
      await tester.pump();
      session.processing = false;
      session.clearStatus();
      await tester.pumpAndSettle();
      expect(tester.getSemantics(editable).id, node);
      expect(tester.widget<TextField>(field).readOnly, isFalse);
      expect(tester.getSemantics(editable).value, '入力した文章を残します。');
    }
  });
}
