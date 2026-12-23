import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'diagnostics.dart';
import 'theme.dart';

/// An open PDF (#874). The system draws its pages (darwin/PdfPages.swift), one
/// at a time and as wide as asked for, so a long document is never in memory
/// as pictures.
class PdfDoc {
  PdfDoc._(this._id, this.pages);

  static const channel = MethodChannel('covey/pdf');

  final int _id;

  /// The size of each page, in points.
  final List<Size> pages;

  /// Null where the system does not open it: damaged, behind a password, or a
  /// system without the means.
  static Future<PdfDoc?> open(Uint8List bytes) async {
    try {
      final at = await channel.invokeMapMethod<String, Object?>('open', {'bytes': bytes});
      final sizes = (at?['pages'] as List? ?? const []).cast<num>();
      if (at == null || sizes.length < 2) return null;
      return PdfDoc._(at['id']! as int, [
        for (var i = 0; i + 1 < sizes.length; i += 2) Size(sizes[i].toDouble(), sizes[i + 1].toDouble()),
      ]);
    } on PlatformException catch (e) {
      diag('pdf', 'not opened: ${e.code}');
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Page [at] as a PNG, [width] pixels wide; null where it cannot be drawn.
  Future<Uint8List?> page(int at, int width) async {
    try {
      return await channel.invokeMethod<Uint8List>('page', {'id': _id, 'page': at, 'width': width});
    } on PlatformException catch (e) {
      diag('pdf', 'page $at not drawn: ${e.code}');
      return null;
    }
  }

  void close() => channel.invokeMethod<void>('close', {'id': _id}).ignore();
}

/// One page: its place is held in its own proportions from the start, so
/// nothing jumps when the picture comes. It is drawn when it is scrolled to.
class PdfPage extends StatefulWidget {
  const PdfPage({super.key, required this.doc, required this.at, this.sharper = 1});

  final PdfDoc doc;
  final int at;

  /// Drawn this many times larger than it stands, to be enlarged.
  final double sharper;

  @override
  State<PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<PdfPage> {
  /// Beyond this a page gains nothing to the eye.
  static const _widest = 3200;

  Uint8List? _picture;
  int _drawn = 0;

  Future<void> _draw(int width) async {
    // Drawn once for the largest it stood: a window made smaller shows the
    // same picture.
    if (width <= _drawn) return;
    _drawn = width;
    final png = await widget.doc.page(widget.at, width);
    if (mounted && png != null && _drawn == width) setState(() => _picture = png);
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.doc.pages[widget.at];
    final picture = _picture;
    return Semantics(
      image: true,
      label: '${widget.at + 1} / ${widget.doc.pages.length}',
      child: AspectRatio(
        aspectRatio: size.width / size.height,
        child: LayoutBuilder(
          builder: (context, box) {
            final width = (box.maxWidth * MediaQuery.devicePixelRatioOf(context) * widget.sharper).round();
            _draw(width.clamp(1, _widest));
            return ColoredBox(
              color: Colors.white,
              child: picture == null
                  ? null
                  : Image.memory(picture, fit: BoxFit.fill, gaplessPlayback: true, filterQuality: FilterQuality.medium),
            );
          },
        ),
      ),
    );
  }
}

/// A page in the flow of a sheet: with an edge, as paper has one, and its
/// number where there is more than one. A tap opens it full screen.
class PdfSheetPage extends StatelessWidget {
  const PdfSheetPage({super.key, required this.doc, required this.at, required this.title});

  final PdfDoc doc;
  final int at;
  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      children: [
        Container(
          foregroundDecoration: BoxDecoration(
            border: Border.all(color: context.colors.hairline),
            borderRadius: BorderRadius.circular(6),
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: GestureDetector(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  fullscreenDialog: true,
                  builder: (_) => _PdfViewer(doc: doc, at: at, title: title),
                ),
              ),
              child: PdfPage(doc: doc, at: at),
            ),
          ),
        ),
        if (doc.pages.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: ExcludeSemantics(child: Text('${at + 1} / ${doc.pages.length}', style: context.type.bodySmall)),
          ),
      ],
    ),
  );
}

/// A page full screen, enlarged with two fingers or the trackpad.
class _PdfViewer extends StatelessWidget {
  const _PdfViewer({required this.doc, required this.at, required this.title});

  final PdfDoc doc;
  final int at;
  final String title;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(
      backgroundColor: Colors.black,
      foregroundColor: Colors.white,
      title: Text(title, overflow: TextOverflow.ellipsis),
    ),
    body: SafeArea(
      child: InteractiveViewer(
        maxScale: 6,
        child: Center(
          child: PdfPage(doc: doc, at: at, sharper: 2.5),
        ),
      ),
    ),
  );
}
