import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:covey_mobile/api.dart';
import 'package:covey_mobile/i18n.dart';
import 'package:covey_mobile/models.dart';
import 'package:covey_mobile/roster.dart';
import 'package:covey_mobile/screens/live_place.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'system_font.dart';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    if (Platform.environment['SHOTS_DIR'] != null) await loadFontsForPictures();
  });

  for (final (name, size) in [('phone', const Size(402, 874)), ('wide', const Size(1000, 860))]) {
    for (final used in [true, false]) {
      testWidgets('who rests stands by department, on a $name, departments ${used ? 'in use' : 'unused'} (#898)', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        http.Response json(Object body) => http.Response(jsonEncode(body), 200);
        Map<String, dynamic> agent(String slug, String dept, [String status = 'sleeping']) => {
          'id': slug,
          'slug': slug,
          'display_name': '${slug[0].toUpperCase()}${slug.substring(1)}',
          'status': status,
          'hired_at': '2026-01-01T00:00:00Z',
          if (used) 'department_id': dept,
        };
        final api = CoveyApi(
          Uri.parse('https://c.example'),
          'k',
          client: MockClient((req) async {
            final p = req.url.path;
            if (p.endsWith('/agents')) {
              return json([
                agent('ada', 'd-support'),
                agent('bruno', 'd-sales'),
                agent('mira', 'd-support'),
                agent('runa', ''),
                agent('tomke', 'd-sales', 'working'),
              ]);
            }
            if (p.endsWith('/departments')) {
              return json([
                {'id': 'd-sales', 'name': 'Vertrieb'},
                {'id': 'd-support', 'name': 'Kundendienst'},
                {'id': 'd-empty', 'name': 'Einkauf'},
              ]);
            }
            if (p.endsWith('/inbox')) return json({'items': [], 'pending': 0});
            return json([]);
          }),
        );
        final roster = Roster(api);
        final strings = await tester.runAsync(() => Strings.load(const Locale('de')));
        final shot = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: shot,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: coveyThemeFor(Brightness.light, size.width).copyWith(platform: TargetPlatform.iOS),
              builder: (context, child) => StringsScope(strings: strings!, child: child!),
              home: Scaffold(
                body: LivePlace(
                  api: api,
                  me: Me(email: 'a@b.c', displayName: 'Ada', role: 'org_admin', teamSurface: true),
                  roster: roster,
                  onOpen: (_, _, _, _) {},
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        expect(tester.takeException(), isNull);
        expect(find.byKey(const ValueKey('bird:runa')), findsOneWidget);
        if (used) {
          double y(Finder f) => tester.getTopLeft(f).dy;
          Finder bird(String id) => find.byKey(ValueKey('bird:$id'));
          final order = [
            y(find.text('In Ruhe')),
            y(find.text('Vertrieb')),
            y(bird('bruno')),
            y(find.text('Kundendienst')),
            y(bird('ada')),
            y(find.text('Ohne Abteilung')),
            y(bird('runa')),
          ];
          expect(order, [...order]..sort());
          expect(find.text('Einkauf'), findsNothing, reason: 'nobody rests there');
          expect(y(bird('tomke')), lessThan(order.first), reason: 'at work, above and ungrouped');
        } else {
          expect(find.text('Ohne Abteilung'), findsNothing);
        }
        final dir = Platform.environment['SHOTS_DIR'];
        if (dir != null && used) {
          await tester.runAsync(() async {
            final box = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
            final data = await (await box.toImage()).toByteData(format: ui.ImageByteFormat.png);
            File('$dir/live-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
          });
        }
        await tester.pumpWidget(const SizedBox());
        roster.dispose();
      });
    }
  }
}
