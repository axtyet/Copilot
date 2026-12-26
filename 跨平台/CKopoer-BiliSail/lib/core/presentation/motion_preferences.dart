import 'package:flutter/widgets.dart';

bool shouldReduceMotion(BuildContext context) {
  // iOS Reduce Motion and the platform's animation-disable request are separate
  // accessibility flags. Either preference uses our existing reduced motion.
  final disableAnimations = MediaQuery.disableAnimationsOf(context);
  final reduceMotion = MediaQuery.reduceMotionOf(context);
  return disableAnimations || reduceMotion;
}

/// An interactive back gesture already moves this subtree. Local transitions
/// should settle immediately and skip the return action on gesture commit.
class BackGestureScope extends InheritedWidget {
  const BackGestureScope({
    super.key,
    required this.active,
    required super.child,
  });

  final bool active;

  static bool activeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<BackGestureScope>()?.active ??
      false;

  @override
  bool updateShouldNotify(BackGestureScope oldWidget) =>
      active != oldWidget.active;
}
