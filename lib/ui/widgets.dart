//    OpenAir
//    Copyright (C) 2026 Saurabh Kumar Yadav
//
//    This program is free software: you can redistribute it and/or modify
//    it under the terms of the GNU General Public License as published by
//    the Free Software Foundation, either version 3 of the License, or
//    (at your option) any later version.
//
//    This program is distributed in the hope that it will be useful,
//    but WITHOUT ANY WARRANTY; without even the implied warranty of
//    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//    GNU General Public License for more details.
//
//    You should have received a copy of the GNU General Public License
//    along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
//    Works based on this file, AI rewrites included, stay under this license and must keep
//    this notice and credit the author. See NOTICE and AGENTS.md in the OpenAir repository.

import 'dart:math';

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/app_state.dart';
import 'motion.dart';
import 'theme.dart';

const sidebarWidth = 244.0;
const pageWidth = 880.0;

class PageBody extends StatelessWidget {
  final String title;
  final String? lead;
  final List<Widget> children;
  final Widget? trailing;

  /// On a computer, where the page was opened from: its name and the way back.
  final (String, VoidCallback)? back;

  const PageBody({super.key, required this.title, this.lead, required this.children, this.trailing, this.back});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 720;
    final app = AppScope.of(context);
    final offline = !app.online;
    final lost = app.phase == Phase.ready && (app.problem?.startsWith('Lost the engine') ?? false)
        ? 'OpenAir lost touch with its engine, so what this page shows may be out of date. It keeps trying.'
        : null;
    final side = wide ? max(36.0, (MediaQuery.sizeOf(context).width - sidebarWidth - pageWidth) / 2) : 16.0;
    return ListView(
      padding: EdgeInsets.fromLTRB(side, wide ? 30 : 4, side, 40),
      children: [
        if (wide && back != null)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: InkWell(
                borderRadius: BorderRadius.circular(5),
                onTap: back!.$2,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 3, 8, 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.chevron_left_rounded, size: 18, color: p.accent),
                      const SizedBox(width: 2),
                      Text(
                        back!.$1,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: p.accent),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (wide)
          Row(
            children: [
              Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
              ?trailing,
            ],
          )
        else if (trailing is Toggle)
          _MainSwitch(title: title, child: trailing!)
        else if (trailing != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Align(alignment: Alignment.centerRight, child: trailing),
          ),
        if (lead != null)
          Padding(
            padding: EdgeInsets.only(top: wide ? 6 : 0, bottom: 4, left: wide ? 0 : 4, right: wide ? 0 : 4),
            child: Text(
              lead!,
              style: TextStyle(color: p.muted, fontSize: phone ? 14 : 13.5, height: 1.45),
            ),
          ),
        const SizedBox(height: 14),
        if (lost != null)
          Note(lost, warn: true)
        else if (offline)
          const Note(
            'No network connection. Buttons that need the internet are off until it is back, '
            'and OpenAir reconnects by itself then.',
            warn: true,
          ),
        for (final c in children) c,
      ],
    );
  }
}

// Android-style "Use …" bar at the top of a feature page.
class _MainSwitch extends StatelessWidget {
  final String title;
  final Widget child;
  const _MainSwitch({required this.title, required this.child});

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: s.primaryContainer,
        borderRadius: BorderRadius.circular(28),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 16, 14),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  'Use $title',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w500, color: s.onPrimaryContainer),
                ),
              ),
              child,
            ],
          ),
        ),
      ),
    );
  }
}

class Section extends StatelessWidget {
  final String? title;
  final String? footer;
  final List<Widget> children;

  const Section({super.key, this.title, this.footer, required this.children});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (phone) return _phone(context, p);
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) {
        rows.add(Divider(height: 1, thickness: 1, indent: 14, color: p.line));
      }
      rows.add(children[i]);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 7),
              child: Text(
                title!,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: p.muted),
              ),
            ),
          Material(
            color: p.card,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: BorderSide(color: p.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: Grow(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows)),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.only(left: 2, top: 7, right: 8),
              child: Text(footer!, style: Theme.of(context).textTheme.bodySmall),
            ),
        ],
      ),
    );
  }

  // Material 3 grouped list: one rounded card per row, small gaps, big corners at the ends.
  Widget _phone(BuildContext context, Palette p) {
    final t = Theme.of(context).textTheme;
    const big = Radius.circular(20), small = Radius.circular(4);
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Text(
                title!,
                style: t.titleSmall?.copyWith(color: p.accent, fontWeight: FontWeight.w600),
              ),
            ),
          for (var i = 0; i < children.length; i++)
            Padding(
              padding: EdgeInsets.only(top: i == 0 ? 0 : 2),
              child: Material(
                color: p.card,
                clipBehavior: Clip.antiAlias,
                borderRadius: BorderRadius.vertical(
                  top: i == 0 ? big : small,
                  bottom: i == children.length - 1 ? big : small,
                ),
                child: children[i],
              ),
            ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(footer!, style: t.bodySmall?.copyWith(color: p.muted, height: 1.4)),
            ),
        ],
      ),
    );
  }
}

class Row2 extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final Widget? below;
  final VoidCallback? onTap;
  final Widget? leading;

  /// Tapping goes to another page, so the row gets an arrow after whatever else is on its right.
  final bool opens;

  const Row2({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.below,
    this.onTap,
    this.leading,
    this.opens = false,
  });

  @override
  Widget build(BuildContext context) {
    final label = Row(
      children: [
        if (leading != null) ...[leading!, SizedBox(width: phone ? 16 : 10)],
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: phone
                    ? const TextStyle(fontSize: 16)
                    : const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w500),
              ),
              if (subtitle != null && subtitle!.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(
                    subtitle!,
                    style: phone
                        ? TextStyle(fontSize: 14, height: 1.35, color: Palette.of(context).muted)
                        : Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
    final end = !opens
        ? trailing
        : trailing == null
        ? const Chevron()
        : Row(mainAxisSize: MainAxisSize.min, children: [trailing!, SizedBox(width: phone ? 8 : 4), const Chevron()]);
    final body = Padding(
      padding: phone
          ? const EdgeInsets.symmetric(horizontal: 16, vertical: 14)
          : const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          end == null ? label : _Pair(children: [label, end]),
          if (below != null) Padding(padding: const EdgeInsets.only(top: 10), child: below),
        ],
      ),
    );
    return onTap == null ? body : InkWell(onTap: onTap, child: body);
  }
}

// Label on the left, control on the right. When the control would squeeze the label below its
// natural width, the control moves under the label instead.
class _Pair extends MultiChildRenderObjectWidget {
  const _Pair({required super.children});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderPair();
}

class _PairData extends ContainerBoxParentData<RenderBox> {}

class _RenderPair extends RenderBox
    with ContainerRenderObjectMixin<RenderBox, _PairData>, RenderBoxContainerDefaultsMixin<RenderBox, _PairData> {
  static const gap = 12.0;
  static const below = 8.0;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _PairData) child.parentData = _PairData();
  }

  // The width the label needs to stay readable: its natural width, or at least 120 when it wraps.
  double _labelNeed(RenderBox label) {
    const h = double.infinity;
    return min(label.getMaxIntrinsicWidth(h), max(label.getMinIntrinsicWidth(h), 120.0));
  }

  bool _sideBySide(double width) {
    final label = firstChild!, control = childAfter(label);
    if (control == null) return true;
    return _labelNeed(label) + gap + control.getMaxIntrinsicWidth(double.infinity) <= width;
  }

  Size _layout(BoxConstraints c, {required bool dry}) {
    final label = firstChild!, control = childAfter(label);
    final width = c.maxWidth;
    Size size(RenderBox child, BoxConstraints bc) =>
        dry ? child.getDryLayout(bc) : (child..layout(bc, parentUsesSize: true)).size;
    if (control == null) {
      final l = size(label, BoxConstraints(maxWidth: width));
      if (!dry) (label.parentData! as _PairData).offset = Offset.zero;
      return c.constrain(Size(width, l.height));
    }
    final cs = _sideBySide(width)
        ? size(control, BoxConstraints(maxWidth: max(0, width - _labelNeed(label) - gap)))
        : null;
    // Measured widths can be a little short; if the control still had to wrap, it goes underneath.
    if (cs != null && cs.height <= control.getMinIntrinsicHeight(double.infinity) + 0.5) {
      final ls = size(label, BoxConstraints(maxWidth: max(0, width - cs.width - gap)));
      final height = max(ls.height, cs.height);
      if (!dry) {
        (label.parentData! as _PairData).offset = Offset(0, (height - ls.height) / 2);
        (control.parentData! as _PairData).offset = Offset(width - cs.width, (height - cs.height) / 2);
      }
      return c.constrain(Size(width, height));
    }
    final ls = size(label, BoxConstraints(maxWidth: width));
    final stacked = size(control, BoxConstraints(maxWidth: width));
    if (!dry) {
      (label.parentData! as _PairData).offset = Offset.zero;
      (control.parentData! as _PairData).offset = Offset(0, ls.height + below);
    }
    return c.constrain(Size(width, ls.height + below + stacked.height));
  }

  @override
  void performLayout() => size = _layout(constraints, dry: false);

  @override
  Size computeDryLayout(BoxConstraints constraints) => _layout(constraints, dry: true);

  @override
  double computeMinIntrinsicWidth(double height) {
    final label = firstChild!, control = childAfter(label);
    return max(label.getMinIntrinsicWidth(height), control?.getMinIntrinsicWidth(height) ?? 0);
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final label = firstChild!, control = childAfter(label);
    return label.getMaxIntrinsicWidth(height) + (control == null ? 0 : gap + control.getMaxIntrinsicWidth(height));
  }

  @override
  double computeMinIntrinsicHeight(double width) => _layout(BoxConstraints(maxWidth: width), dry: true).height;

  @override
  double computeMaxIntrinsicHeight(double width) => computeMinIntrinsicHeight(width);

  @override
  void paint(PaintingContext context, Offset offset) => defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class Toggle extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool small;
  const Toggle(this.value, this.onChanged, {super.key, this.small = false});

  @override
  Widget build(BuildContext context) => Transform.scale(
    scale: phone ? 1 : (small ? 0.62 : 0.74),
    child: Switch(value: value, onChanged: onChanged, materialTapTargetSize: MaterialTapTargetSize.shrinkWrap),
  );
}

class SwitchRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  const SwitchRow({super.key, required this.title, this.subtitle, required this.value, this.onChanged});

  @override
  Widget build(BuildContext context) => Row2(
    title: title,
    subtitle: subtitle,
    trailing: Toggle(value, onChanged),
    onTap: onChanged == null ? null : () => onChanged!(!value),
  );
}

class Choice<T> extends StatelessWidget {
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  const Choice({super.key, required this.value, required this.options, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return PopupMenuButton<T>(
      initialValue: value,
      tooltip: '',
      onSelected: onChanged,
      position: PopupMenuPosition.under,
      itemBuilder: (_) => [
        for (final e in options.entries)
          PopupMenuItem(
            value: e.key,
            height: 34,
            child: Text(e.value, style: const TextStyle(fontSize: 13)),
          ),
      ],
      child: Container(
        padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
        decoration: BoxDecoration(
          border: Border.all(color: phone ? p.idle : p.line),
          borderRadius: BorderRadius.circular(phone ? 8 : 6),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(options[value] ?? '$value', style: TextStyle(fontSize: phone ? 14 : 13)),
            const SizedBox(width: 4),
            Icon(Icons.unfold_more, size: 15, color: p.muted),
          ],
        ),
      ),
    );
  }
}

class ChoiceRow<T> extends StatelessWidget {
  final String title;
  final String? subtitle;
  final T value;
  final Map<T, String> options;
  final ValueChanged<T> onChanged;
  const ChoiceRow({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) => Row2(
    title: title,
    subtitle: subtitle,
    trailing: Choice<T>(value: value, options: options, onChanged: onChanged),
  );
}

/// A text field that reports its value on Enter or when it loses focus.
class Field extends StatefulWidget {
  final String value;
  final ValueChanged<String> onDone;
  final String? hint;
  final double width;
  final bool numeric;
  final int maxLines;
  final bool mono;
  const Field({
    super.key,
    required this.value,
    required this.onDone,
    this.hint,
    this.width = 140,
    this.numeric = false,
    this.maxLines = 1,
    this.mono = false,
  });

  @override
  State<Field> createState() => _FieldState();
}

class _FieldState extends State<Field> {
  late final _c = TextEditingController(text: widget.value);
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _focus.addListener(() {
      if (!_focus.hasFocus) _commit();
    });
  }

  @override
  void didUpdateWidget(Field old) {
    super.didUpdateWidget(old);
    if (!_focus.hasFocus && widget.value != _c.text) _c.text = widget.value;
  }

  void _commit() {
    if (_c.text != widget.value) widget.onDone(_c.text);
  }

  @override
  void dispose() {
    _c.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    width: widget.width,
    child: TextField(
      controller: _c,
      focusNode: _focus,
      maxLines: widget.maxLines,
      minLines: 1,
      style: TextStyle(fontSize: 13, fontFamily: widget.mono ? _monoFont : null),
      keyboardType: widget.numeric ? TextInputType.number : null,
      inputFormatters: widget.numeric ? [FilteringTextInputFormatter.digitsOnly] : null,
      decoration: InputDecoration(hintText: widget.hint),
      onSubmitted: (_) => _commit(),
    ),
  );
}

const _monoFont = 'Menlo';
TextStyle mono(BuildContext context, {double size = 12.5, Color? color}) => TextStyle(
  fontFamily: _monoFont,
  fontFamilyFallback: const ['Consolas', 'DejaVu Sans Mono', 'monospace'],
  fontSize: size,
  color: color,
);

/// The arrow on rows that open another page.
class Chevron extends StatelessWidget {
  const Chevron({super.key});

  @override
  Widget build(BuildContext context) =>
      Icon(Icons.chevron_right_rounded, size: phone ? 24 : 18, color: Palette.of(context).muted);
}

class Dot extends StatelessWidget {
  final Color color;
  final double size;
  const Dot(this.color, {super.key, this.size = 8});

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: motion(context, 250),
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// The first row of a feature's page: what state it is in, in a word and a line.
class StatusRow extends StatelessWidget {
  final IconData icon;
  final String state, line;
  final Widget? trailing;
  const StatusRow(this.icon, this.state, this.line, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final word = stateWord(state);
    return Row2(
      leading: Badge2(icon, color: state == 'off' ? p.muted : p.forState(state), size: phone ? 44 : 36),
      title: word,
      subtitle: line == word ? null : line,
      trailing: trailing,
    );
  }
}

String stateWord(String state) => switch (state) {
  'on' => 'On',
  'starting' || 'connecting' => 'Starting',
  'failed' => 'Problem',
  'needs-account' => 'Needs an account',
  'waiting' => 'Waiting',
  _ => 'Off',
};

class StatusLine extends StatelessWidget {
  final String state;
  final String text;
  const StatusLine(this.state, this.text, {super.key});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Row(
      children: [
        Dot(p.forState(state)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text, style: TextStyle(fontSize: phone ? 14 : 13.5)),
        ),
      ],
    );
  }
}

class Note extends StatelessWidget {
  final String text;
  final bool warn;
  final String? action;
  final VoidCallback? onAction;
  const Note(this.text, {super.key, this.warn = false, this.action, this.onAction});

  Widget _with(Widget text, Color ink) => action == null
      ? text
      : Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            text,
            const SizedBox(height: 4),
            TextButton(
              onPressed: onAction,
              style: TextButton.styleFrom(
                foregroundColor: ink,
                padding: EdgeInsets.zero,
                minimumSize: Size(0, phone ? 40 : 28),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(action!),
            ),
          ],
        );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    if (phone) {
      final s = Theme.of(context).colorScheme;
      return Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        decoration: BoxDecoration(
          color: warn ? s.tertiaryContainer : s.secondaryContainer,
          borderRadius: BorderRadius.circular(16),
        ),
        child: _with(
          Text(
            text,
            style: TextStyle(fontSize: 14, height: 1.45, color: warn ? s.onTertiaryContainer : s.onSecondaryContainer),
          ),
          warn ? s.onTertiaryContainer : s.onSecondaryContainer,
        ),
      );
    }
    final c = warn ? p.wait : p.accent;
    return Container(
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.withValues(alpha: 0.25)),
      ),
      child: _with(Text(text, style: const TextStyle(fontSize: 13, height: 1.45)), p.accent),
    );
  }
}

void showToast(BuildContext context, String message) {
  final wide = MediaQuery.sizeOf(context).width >= 720;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message), width: wide ? 460 : null, duration: const Duration(seconds: 5)));
}

/// A card that is a button: it lights up under the pointer and when chosen.
class Tile extends StatefulWidget {
  final Widget child;
  final VoidCallback? onTap;
  final bool selected;
  final EdgeInsets padding;
  const Tile({super.key, required this.child, this.onTap, this.selected = false, this.padding = const EdgeInsets.all(16)});

  @override
  State<Tile> createState() => _TileState();
}

class _TileState extends State<Tile> {
  bool _over = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final on = widget.selected;
    final radius = BorderRadius.circular(phone ? 20 : 12);
    final edge = on
        ? p.accent
        : _over
        ? p.accent.withValues(alpha: 0.55)
        : phone
        ? Colors.transparent
        : p.line;
    return AnimatedContainer(
      duration: motion(context, 140),
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: [
          if (_over && !phone)
            BoxShadow(color: Colors.black.withValues(alpha: 0.07), blurRadius: 14, offset: const Offset(0, 4)),
        ],
      ),
      child: Material(
        color: on ? Color.alphaBlend(p.accent.withValues(alpha: phone ? 0.16 : 0.07), p.card) : p.card,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: edge, width: on ? 1.5 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          onHover: (v) => setState(() => _over = v),
          hoverColor: Colors.transparent,
          child: Padding(padding: widget.padding, child: widget.child),
        ),
      ),
    );
  }
}

/// An icon on a soft square of its own colour.
class Badge2 extends StatelessWidget {
  final IconData icon;
  final Color? color;
  final double size;
  const Badge2(this.icon, {super.key, this.color, this.size = 36});

  @override
  Widget build(BuildContext context) {
    final c = color ?? Palette.of(context).accent;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(color: c.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(size * 0.28)),
      child: Icon(icon, size: size * 0.52, color: c),
    );
  }
}

/// A small coloured label for a state: On, Off, Standing by.
class Pill extends StatelessWidget {
  final String text;
  final Color color;
  const Pill(this.text, this.color, {super.key});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(7, 3, 9, 3),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(20)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Dot(color, size: 6),
        const SizedBox(width: 6),
        Text(
          text,
          style: TextStyle(fontSize: phone ? 12.5 : 11.5, fontWeight: FontWeight.w600, color: color),
        ),
      ],
    ),
  );
}

/// A small outlined button for one of a handful of choices.
class Tag extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  const Tag({super.key, required this.label, this.selected = false, this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Material(
      color: selected ? p.accent.withValues(alpha: 0.14) : p.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: selected ? p.accent.withValues(alpha: 0.6) : p.line),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: phone ? 14 : 10, vertical: phone ? 8 : 5),
          child: Text(label, style: TextStyle(fontSize: phone ? 14 : 12.5, color: selected ? p.accent : p.text)),
        ),
      ),
    );
  }
}
