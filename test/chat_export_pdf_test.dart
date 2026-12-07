import 'dart:io';

import 'package:deepseek_glass/services/chat_export_pdf.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('rich multipage searchable text', () async {
    final bytes = await buildChatDocumentPdf(
      title: '范式级别判断 · La Dame aux camélias',
      turns: [
        ChatPdfTurn(
          label: 'DeepSeek',
          body: [
            '# 数据库知识',
            ...List.generate(100, (i) => '第一段第$i：榴园与矩阵。 数据库规范'),
            '| 课程 | 课时 |\n| -- | -- |\n| 线性代数 | 第六课 |',
            '~~~dart\nvoid main() {\n  print("矩阵");\n}\n~~~',
            r'$$\sum_{i=1}^n x_i$$',
            '~~~mermaid\nflowchart LR\n A["甲"] --> B["乙"]\n~~~',
            '末尾可搜索验收',
          ].join('\n\n'),
          references: ['[D1.2] 线代讲义第 2 页'],
        ),
      ],
      accent: PdfColors.blue500,
    );
    final capture = Platform.environment['GLASSSEEK_PDF_TEST_OUTPUT'];
    if (capture != null) File(capture).writeAsBytesSync(bytes);
    final raw = String.fromCharCodes(bytes);
    expect(raw, contains('/ToUnicode'));
    expect(raw, isNot(contains('/Subtype /Image')));
    expect(bytes.length, greaterThan(1000));
  });
}
