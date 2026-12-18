import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:universal_document_viewer/spreadsheet.dart';
import 'package:universal_document_viewer/testing.dart';

/// Links in spreadsheets: where they point, and what following one does.
void main() {
  Worksheet first(List<XlsxTestSheet> sheets, {String definedNames = ''}) =>
      XlsxReader.read(buildXlsx(sheets, definedNames: definedNames)).sheets.first;

  group('reading links', () {
    test('a file link with a place in it keeps both', () {
      final sheet = first([
        const XlsxTestSheet(
          'S',
          {'A1': 'doc', 'A2': 'site'},
          linkTargets: {'rId7': 'https://example.com/report.html', 'rId8': 'https://example.com/'},
          afterSheetData:
              '<hyperlinks xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
              '<hyperlink ref="A1" r:id="rId7" location="part2"/><hyperlink ref="A2" r:id="rId8"/></hyperlinks>',
        ),
      ]);
      expect(sheet.hyperlinks, {
        (row: 0, column: 0): 'https://example.com/report.html#part2',
        (row: 1, column: 0): 'https://example.com/',
      });
    });

    test('HYPERLINK() formulas link their cell', () {
      final sheet = first([
        const XlsxTestSheet('S', {
          'A1': XlsxTestFormula('HYPERLINK("https://example.com/?q=""x""","Example")', cached: 'Example'),
          'A2': XlsxTestFormula('_xlfn.hyperlink( "#\'Bob\'\'s Sheet\'!B2" )', cached: '#Bob'),
          'A3': XlsxTestFormula('HYPERLINK(B3, "go")', cached: 'go'),
          'B3': 'www.example.org',
          'A4': XlsxTestFormula('HYPERLINK("https://" & B3)', cached: 'x'),
          'A5': XlsxTestFormula('SUM(B1:B2)', cached: 0),
          'A6': XlsxTestFormula('HYPERLINK(\$B\$9)', cached: 0),
        }, afterSheetData: '<hyperlinks><hyperlink ref="A1" location="S!C1"/></hyperlinks>'),
      ]);
      expect(sheet.hyperlinks, {
        // A <hyperlink> on the same cell wins over the formula.
        (row: 0, column: 0): '#S!C1',
        (row: 1, column: 0): "#'Bob''s Sheet'!B2",
        (row: 2, column: 0): 'www.example.org',
      }, reason: 'a computed address (A4), an empty cell (A6) and other formulas link nothing');
    });

    test('defined names are read with their scope', () {
      final book = XlsxReader.read(
        buildXlsx(
          [
            const XlsxTestSheet('One', {'A1': 1}),
            const XlsxTestSheet('Two', {'A1': 2}),
          ],
          definedNames:
              r'<definedName name="Total">Two!$B$2</definedName>'
              r'<definedName name="Local" localSheetId="1">Two!$C$3</definedName>'
              r'<definedName name="_xlnm.Print_Area" localSheetId="0">One!$A$1:$B$2</definedName>'
              r'<definedName name="Secret" hidden="1">One!$A$1</definedName>'
              r'<definedName name="Nowhere" localSheetId="9">One!$A$1</definedName>',
        ),
      );
      expect(
        [for (final n in book.definedNames) (n.name, n.refersTo, n.sheetIndex, n.hidden, n.isBuiltIn)],
        [
          ('Total', r'Two!$B$2', null, false, false),
          ('Local', r'Two!$C$3', 1, false, false),
          ('_xlnm.Print_Area', r'One!$A$1:$B$2', 0, false, true),
          ('Secret', r'One!$A$1', null, true, false),
        ],
      );
      expect(const Workbook([]).definedNames, isEmpty);
    });

    test('CSV fields that are only an address become links', () {
      final sheet = CsvReader.read(
        'name,site,mail\n'
        'a,https://example.com/x?y=1,someone@example.com\n'
        'b, www.example.org ,not a link http://x.y\n'
        'c,http://,@handle\n',
      ).sheets.single;
      expect(sheet.hyperlinks, {
        (row: 1, column: 1): 'https://example.com/x?y=1',
        (row: 1, column: 2): 'mailto:someone@example.com',
        (row: 2, column: 1): 'https://www.example.org',
      });
      expect(sheet.rows[2][1]!.text, ' www.example.org ', reason: 'the text stays as written');
    });

    test('CSV links stop at a limit', () {
      final text = List.filled(100010, 'https://example.com').join('\n');
      expect(CsvReader.read(text).sheets.single.hyperlinks.length, 100000);
    });

    test('CSV e-mail addresses need a top-level domain of letters', () {
      final sheet = CsvReader.read(
        'a,b,c,d,e\n'
        '100@1.25,a@b.c,x@mail.example.co.uk,"${'1.' * 1000}@${'2.' * 500}3",me@host.de\n',
      ).sheets.single;
      expect(sheet.hyperlinks, {
        (row: 1, column: 2): 'mailto:x@mail.example.co.uk',
        (row: 1, column: 4): 'mailto:me@host.de',
      });
    });

    test('HYPERLINK() cells and <hyperlink>s share one limit', () {
      final sheet = first([
        XlsxTestSheet('S', {
          for (var r = 1; r <= 99995; r++) 'A$r': const XlsxTestFormula('HYPERLINK("https://e.com")', cached: 'e'),
        }, afterSheetData: '<hyperlinks><hyperlink ref="B1:B20" location="S!A1"/></hyperlinks>'),
      ]);
      expect(sheet.hyperlinks.length, 100000);
    });
  });

  group('following links', () {
    Future<SpreadsheetController> load(WidgetTester tester) async {
      final controller = SpreadsheetController();
      addTearDown(controller.dispose);
      await tester.runAsync(
        () => controller.loadBytes(
          buildXlsx(
            [
              XlsxTestSheet(
                'Start',
                {
                  'A1': 'to Bob',
                  'A2': 'missing',
                  'A3': 'named',
                  'A4': 'hidden',
                  for (var r = 1; r <= 300; r++) 'B$r': r,
                },
                afterSheetData:
                    '<hyperlinks>'
                    '<hyperlink ref="A1" location="\'Bob\'\'s Sheet\'!B150"/>'
                    '<hyperlink ref="A2" location="NoSuchName"/>'
                    '<hyperlink ref="A3" location="Target"/>'
                    '<hyperlink ref="A4" location="Secret!A1"/>'
                    '</hyperlinks>',
              ),
              XlsxTestSheet("Bob's Sheet", {for (var r = 1; r <= 300; r++) 'B$r': r, 'D5': 'x'}),
              const XlsxTestSheet('Secret', {'A1': 'hush'}, state: 'hidden'),
            ],
            definedNames:
                r'''<definedName name="Target">'Bob''s Sheet'!$B$200</definedName>'''
                r'''<definedName name="Spot" localSheetId="1">'Bob''s Sheet'!$D$5</definedName>'''
                r'''<definedName name="Spot">Start!$B$3</definedName>'''
                r'''<definedName name="Two">('Bob''s Sheet'!$B$7,Start!$B$9)</definedName>'''
                r'''<definedName name="Rate">0.07</definedName>''',
          ),
        ),
      );
      return controller;
    }

    Future<void> pumpGrid(WidgetTester tester, SpreadsheetController controller) async {
      tester.view.physicalSize = const Size(800, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: SpreadsheetView(controller: controller)),
        ),
      );
      await tester.pump();
    }

    testWidgets('sheet names match in any case; quotes, \$ and # are fine', (tester) async {
      final controller = await load(tester);
      expect(controller.openInternalLink("#'BOB''S SHEET'!\$B\$3"), isTrue);
      expect(controller.activeSheetIndex, 1);
      expect(controller.selection.value, const GridSelection.cell(2, 1));
      expect(controller.openInternalLink('start!b4'), isTrue);
      expect(controller.activeSheetIndex, 0);
    });

    testWidgets('columns, rows and ranges are selected', (tester) async {
      final controller = await load(tester);
      expect(controller.openInternalLink("'Bob''s Sheet'!B:B"), isTrue);
      expect(controller.activeSheetIndex, 1);
      expect(controller.selection.value, const GridSelection.column(1));
      expect(controller.openInternalLink(r"'Bob''s Sheet'!$4:$4"), isTrue);
      expect(controller.selection.value, const GridSelection.row(3));
      expect(controller.openInternalLink('Start!B5:B3'), isTrue);
      expect(controller.activeSheetIndex, 0);
      final range = controller.selection.value!;
      expect((range.activeRow, range.activeColumn), (2, 1), reason: 'the top left is the active cell');
      expect((range.anchorRow, range.anchorColumn), (4, 1));
    });

    testWidgets('defined names: workbook-wide, sheet-scoped, multi-area; formulas fail', (tester) async {
      final controller = await load(tester);
      expect(controller.openInternalLink('target'), isTrue);
      expect(controller.activeSheetIndex, 1);
      expect(controller.selection.value, const GridSelection.cell(199, 1));
      // On Bob's sheet its own Spot wins over the workbook's.
      expect(controller.openInternalLink('Spot'), isTrue);
      expect(controller.selection.value, const GridSelection.cell(4, 3));
      controller.switchSheet(0);
      expect(controller.openInternalLink('Spot'), isTrue);
      expect((controller.activeSheetIndex, controller.selection.value), (0, const GridSelection.cell(2, 1)));
      expect(controller.openInternalLink("'Bob''s Sheet'!Spot"), isTrue);
      expect((controller.activeSheetIndex, controller.selection.value), (1, const GridSelection.cell(4, 3)));
      expect(controller.openInternalLink('Two'), isTrue);
      expect(controller.selection.value, const GridSelection.cell(6, 1));
      expect(controller.openInternalLink('Rate'), isFalse);
      expect(controller.openInternalLink('NoSuchName'), isFalse);
      // Go To takes names too.
      expect(controller.goToCell('TARGET'), isTrue);
      expect((controller.goToTarget?.row, controller.goToTarget?.column), (199, 1));
    });

    testWidgets('a place past the data is gone to but not selected; one starting inside selects its part', (
      tester,
    ) async {
      final controller = SpreadsheetController();
      addTearDown(controller.dispose);
      await tester.runAsync(
        () => controller.loadBytes(
          buildXlsx(
            [
              const XlsxTestSheet('Start', {'A1': 'go'}),
              XlsxTestSheet('Small', {
                for (final c in ['A', 'B', 'C'])
                  for (var r = 1; r <= 5; r++) '$c$r': '$c$r',
              }),
            ],
            definedNames:
                r'<definedName name="Column">Small!$A$1:$A$1000</definedName>'
                r'<definedName name="Far">Small!$H$20</definedName>'
                r'<definedName name="Umsätze.Q1?">Small!$B$2</definedName>'
                r'<definedName name="売上">Small!$C$3</definedName>',
          ),
        ),
      );
      void expectRange(GridSelection? range, (int, int) active, (int, int) anchor) {
        expect((range!.activeRow, range.activeColumn), active);
        expect((range.anchorRow, range.anchorColumn), anchor);
      }

      expect(controller.openInternalLink('Small!H20'), isTrue);
      expect(controller.activeSheetIndex, 1);
      expect(controller.selection.value, isNull, reason: 'not the last data cell, C5');
      expect(controller.openInternalLink('B2'), isTrue);
      expect(controller.selection.value, const GridSelection.cell(1, 1));
      expect(controller.openInternalLink('Far'), isTrue);
      expect(controller.selection.value, isNull, reason: 'an earlier selection does not stay');
      expect(controller.openInternalLink('Column'), isTrue);
      expectRange(controller.selection.value, (0, 0), (4, 0));
      expect(controller.openInternalLink('A3:Z99'), isTrue);
      expectRange(controller.selection.value, (2, 0), (4, 2));
      expect(controller.openInternalLink('10:12'), isTrue);
      expect(controller.selection.value, isNull);
      expect(controller.openInternalLink('2:2'), isTrue);
      expect(controller.selection.value, const GridSelection.row(1));
      expect(controller.openInternalLink('F:F'), isTrue);
      expect(controller.selection.value, isNull);
      expect(controller.openInternalLink('B:D'), isTrue);
      expectRange(controller.selection.value, (0, 1), (4, 2));
      // Names in any script, with `.` and `?` after the first character.
      expect(controller.openInternalLink('umsätze.q1?'), isTrue);
      expect(controller.selection.value, const GridSelection.cell(1, 1));
      expect(controller.openInternalLink('Small!売上'), isFalse, reason: 'workbook-wide, not scoped to Small');
      expect(controller.openInternalLink('売上'), isTrue);
      expect(controller.selection.value, const GridSelection.cell(2, 2));
    });

    testWidgets('a hidden sheet is not unhidden', (tester) async {
      final controller = await load(tester);
      expect(controller.sheetNames, ['Start', "Bob's Sheet"]);
      expect(controller.openInternalLink('Secret!A1'), isFalse);
      expect(controller.sheetNames, ['Start', "Bob's Sheet"]);
      expect(controller.activeSheetIndex, 0);
    });

    Future<void> openLinkOf(WidgetTester tester, String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open link'));
      await tester.pumpAndSettle();
    }

    testWidgets('a cross-sheet link scrolls to and selects its cell', (tester) async {
      final controller = await load(tester);
      await pumpGrid(tester, controller);
      await openLinkOf(tester, 'to Bob');
      expect(controller.activeSheetIndex, 1);
      expect(controller.selection.value, const GridSelection.cell(149, 1));
      expect(controller.verticalController.offset, greaterThan(0));
      expect(find.bySemanticsLabel('Row 150'), findsOneWidget, reason: 'the target row is on screen');
      expect(find.text("Couldn't open this link."), findsNothing);
    });

    testWidgets('a defined-name link goes to its place', (tester) async {
      final controller = await load(tester);
      await pumpGrid(tester, controller);
      await openLinkOf(tester, 'named');
      expect(controller.activeSheetIndex, 1);
      expect(controller.selection.value, const GridSelection.cell(199, 1));
      expect(find.bySemanticsLabel('Row 200'), findsOneWidget);
    });

    testWidgets('a link that goes nowhere says so', (tester) async {
      final controller = await load(tester);
      await pumpGrid(tester, controller);
      await openLinkOf(tester, 'missing');
      expect(find.text("Couldn't open this link."), findsOneWidget);
      expect(controller.activeSheetIndex, 0);

      ScaffoldMessenger.of(tester.element(find.byType(SpreadsheetView))).removeCurrentSnackBar();
      await tester.pumpAndSettle();
      await openLinkOf(tester, 'hidden');
      expect(find.text("Couldn't open this link."), findsOneWidget);
    });

    testWidgets('a web link that fails to launch says so instead of throwing', (tester) async {
      final controller = SpreadsheetController();
      addTearDown(controller.dispose);
      await tester.runAsync(
        () => controller.loadBytes(
          buildXlsx([
            const XlsxTestSheet('S', {
              'A1': XlsxTestFormula('HYPERLINK("www.example.com","web")', cached: 'web'),
              'A2': XlsxTestFormula('HYPERLINK("javascript:alert(1)","bad")', cached: 'bad'),
            }),
          ]),
        ),
      );
      await pumpGrid(tester, controller);
      // The platform throws: the viewer says the link didn't open.
      final launched = <Object?>[];
      const channel = MethodChannel('plugins.flutter.io/url_launcher');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        launched.add((call.arguments as Map)['url']);
        throw PlatformException(code: 'nope');
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
      await openLinkOf(tester, 'web');
      expect(tester.takeException(), isNull);
      expect(launched, ['https://www.example.com']);
      expect(find.text("Couldn't open this link."), findsOneWidget);

      await tester.tap(find.text('bad'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('bad'));
      await tester.pumpAndSettle();
      expect(find.text('Open link'), findsNothing, reason: 'only web, mail and phone links open');
    });

    testWidgets('a CSV address cell offers Open link', (tester) async {
      final controller = SpreadsheetController(format: DocumentFormat.csv);
      addTearDown(controller.dispose);
      await tester.runAsync(() => controller.loadBytes(utf8.encode('site\nwww.example.com\n')));
      await pumpGrid(tester, controller);
      await tester.tap(find.text('www.example.com'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('www.example.com'));
      await tester.pumpAndSettle();
      expect(find.text('Open link'), findsOneWidget);
    });
  });
}
