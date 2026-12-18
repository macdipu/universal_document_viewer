import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// How the text views draw a link: the theme's primary colour, underlined.
TextStyle linkTextStyle(BuildContext context) {
  final color = Theme.of(context).colorScheme.primary;
  return TextStyle(color: color, decoration: TextDecoration.underline, decorationColor: color);
}

/// A stretch of text from [start] to [end] (exclusive), drawn with [style]
/// over the text's own and, for a link, tapped through [recognizer].
typedef SpanMark = ({int start, int end, TextStyle? style, GestureRecognizer? recognizer});

/// [text] cut into spans wherever one of [matches] (search highlights) or
/// [links] begins or ends. Each list must be sorted and its marks must not
/// overlap one another; a match inside a link keeps the link's recognizer
/// and gets both styles, the match's on top.
List<InlineSpan> markedSpans(String text, {List<SpanMark> matches = const [], List<SpanMark> links = const []}) {
  final cuts = <int>{0, text.length};
  for (final mark in [...matches, ...links]) {
    cuts
      ..add(mark.start.clamp(0, text.length))
      ..add(mark.end.clamp(0, text.length));
  }
  final points = cuts.toList()..sort();
  final spans = <InlineSpan>[];
  var match = 0;
  var link = 0;
  for (var i = 0; i + 1 < points.length; i++) {
    final from = points[i];
    final to = points[i + 1];
    while (match < matches.length && matches[match].end <= from) {
      match++;
    }
    while (link < links.length && links[link].end <= from) {
      link++;
    }
    final inMatch = match < matches.length && matches[match].start <= from ? matches[match] : null;
    final inLink = link < links.length && links[link].start <= from ? links[link] : null;
    final style = switch ((inLink?.style, inMatch?.style)) {
      (final a?, final b?) => a.merge(b),
      (final a, final b) => a ?? b,
    };
    spans.add(TextSpan(text: text.substring(from, to), style: style, recognizer: inLink?.recognizer));
  }
  return spans;
}
