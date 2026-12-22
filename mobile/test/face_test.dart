import 'package:covey_mobile/face.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The same agent must look the same in the app as in the browser (#337).
  // These are the values of hash() in web/src/components/Gesicht.tsx, taken
  // from node with that function verbatim.
  test('the face hash is the web hash, bit for bit', () {
    const web = {
      '': 2166136261,
      'bea': 1303265843,
      'support-1': 1657807466,
      'people-department': 1353237635,
      'tester-1': 1438694960,
      'Ünïcødé-agent': 595984648,
    };
    web.forEach((slug, want) => expect(faceHash(slug), want, reason: slug));
  });

  // The traits bauplan() in Gesicht.tsx yields for these slugs, from node with
  // that function verbatim: plumage = h % 8, build = floor(h / 8) % 4,
  // mirrored = floor(h / 32) % 2 === 1.
  test('the same slug gives the same bird as on the web', () {
    const web = {
      'bea': (plumage: 3, form: 2, mirrored: true),
      'support-1': (plumage: 2, form: 1, mirrored: true),
      'people-department': (plumage: 3, form: 0, mirrored: false),
      'tester-1': (plumage: 0, form: 2, mirrored: true),
    };
    web.forEach((slug, want) => expect(faceTraits(slug), want, reason: slug));
  });

  test('every path of the bird parses, and a build is as wide as the web draws it', () {
    // Body 0 runs from x 10 to x 90 and down to y 89 in the 100-unit grid.
    final body = svgPath('M10 58C10 35 25 15 51 15S90 37 90 60C90 80 74 89 49 89S10 79 10 58Z').getBounds();
    expect(body.left, closeTo(10, 0.5));
    expect(body.right, closeTo(90, 0.5));
    expect(body.bottom, closeTo(89, 0.5));
    // Relative moves and repeated pairs: the legs end on the ground at y 95.
    final legs = svgPath('M40 85l-1 10h-3m24-10 2 10h4').getBounds();
    expect(legs, const Rect.fromLTRB(36, 85, 66, 95));
  });

  test('the state follows the web: stopped, asleep, otherwise working', () {
    expect(faceStateOf(killed: true, status: 'sleeping'), FaceState.killed);
    expect(faceStateOf(killed: false, status: 'sleeping'), FaceState.sleeping);
    expect(faceStateOf(killed: false, status: 'triggered'), FaceState.working);
  });

  testWidgets('faces paint in every state, and stand still with reduced motion', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Row(
          children: [
            Face(slug: 'bea'),
            Face(slug: 'bob', state: FaceState.sleeping),
            Face(slug: 'cid', state: FaceState.killed),
            Face(slug: 'dan', state: FaceState.waiting),
            Face(slug: 'eve', state: FaceState.thinking),
            Face(slug: 'fay', talk: FaceTalk.speaking, mouth: 0.6),
          ],
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(Face), findsNWidgets(6));
    await tester.pumpWidget(const SizedBox());

    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: MaterialApp(home: Face(slug: 'bea')),
      ),
    );
    // No clock running: nothing scheduled, so the tree settles at once.
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });
}
