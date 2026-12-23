import 'dart:ui' as ui;

import 'package:covey_mobile/light.dart';
import 'package:covey_mobile/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

// An agent's colour as light from above: where it falls and where it is gone.

const _tint = Color(0xFFFF0000);

/// How far the pixel at [x], [y] is from the page towards the tint.
Future<int Function(int x, int y)> _drawn(WidgetTester tester, LightFade fade, {Color? tint = _tint}) async {
  final key = GlobalKey();
  tester.view.physicalSize = const Size(400, 600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: coveyTheme(Brightness.light),
      home: RepaintBoundary(
        key: key,
        child: PlumageLight(
          tint: tint,
          fade: fade,
          child: Scaffold(appBar: AppBar()),
        ),
      ),
    ),
  );
  final data = (await tester.runAsync(() async {
    final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
    return image.toByteData(format: ui.ImageByteFormat.rawRgba);
  }))!;
  // The page is white and the tint red: what green lost is the light.
  return (x, y) => 255 - data.getUint8((y * 400 + x) * 4 + 1);
}

void main() {
  testWidgets('in a conversation it falls through the bar and fades towards the list and downwards', (tester) async {
    final at = await _drawn(tester, LightFade.start);
    expect(at(390, 2), greaterThan(60), reason: 'behind the bar');
    expect(at(1, 2), lessThan(4), reason: 'no edge at the list');
    expect(at(390, 150), inExclusiveRange(4, at(390, 60)));
    expect(at(390, 305), 0);
  });

  testWidgets('with the sheet beside it, it fades to both sides', (tester) async {
    final at = await _drawn(tester, LightFade.both);
    expect(at(200, 2), greaterThan(60));
    expect(at(398, 2), lessThan(4));
  });

  testWidgets('a sheet is lit over its whole width; without an agent there is no light', (tester) async {
    final sheet = await _drawn(tester, LightFade.none);
    expect(sheet(1, 2), closeTo(sheet(398, 2), 2));
    expect(sheet(1, 2), greaterThan(40));
    final none = await _drawn(tester, LightFade.start, tint: null);
    expect(none(390, 2), 0);
  });
}
