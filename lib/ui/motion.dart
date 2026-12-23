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

import 'package:material_ui/material_ui.dart';

/// How long an animation runs: not at all when the system asks for less motion.
Duration motion(BuildContext context, int ms) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : Duration(milliseconds: ms);

/// Fades in and settles upwards a little, once, when it first shows up.
class Appear extends StatefulWidget {
  final Widget child;
  final double rise;
  final int ms;
  const Appear({super.key, required this.child, this.rise = 6, this.ms = 200});

  @override
  State<Appear> createState() => _AppearState();
}

class _AppearState extends State<Appear> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this);
  late final _curve = CurvedAnimation(parent: _c, curve: Curves.easeOutCubic);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final d = motion(context, widget.ms);
    if (d == Duration.zero) {
      _c.value = 1;
    } else {
      _c
        ..duration = d
        ..forward();
    }
  }

  @override
  void dispose() {
    _curve.dispose();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _curve,
    child: AnimatedBuilder(
      animation: _curve,
      builder: (_, child) => Transform.translate(offset: Offset(0, widget.rise * (1 - _curve.value)), child: child),
      child: widget.child,
    ),
  );
}

/// Text that fades over to its next wording.
class SwapText extends StatelessWidget {
  final String text;
  final TextStyle? style;
  final TextAlign? align;
  const SwapText(this.text, {super.key, this.style, this.align});

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: motion(context, 220),
    reverseDuration: motion(context, 90),
    switchInCurve: Curves.easeOutCubic,
    layoutBuilder: (now, before) => Stack(
      alignment: align == TextAlign.center ? Alignment.topCenter : Alignment.topLeft,
      children: [...before, ?now],
    ),
    child: Text(text, key: ValueKey(text), style: style, textAlign: align),
  );
}

/// Grows and shrinks with what is in it.
class Grow extends StatelessWidget {
  final Widget child;
  const Grow({super.key, required this.child});

  @override
  Widget build(BuildContext context) => MediaQuery.disableAnimationsOf(context)
      ? child
      : AnimatedSize(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: child,
        );
}
