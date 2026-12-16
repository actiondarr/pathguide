import 'package:flutter/material.dart';

/// Shared control construction for walking tasks. Keeps native Material button
/// semantics and focus behavior; callers own availability and task transitions.
/// A 56 logical pixel minimum height applies to both visual and screen-reader
/// interaction. Labels must describe the actual action, not a generic icon.
Widget walkingActionButton({
  Key? key,
  FocusNode? focusNode,
  required Widget label,
  required VoidCallback? onPressed,
  bool primary = false,
  IconData? icon,
}) {
  const minimumSize = Size(56, 56);
  if (primary) {
    final style = FilledButton.styleFrom(minimumSize: minimumSize);
    return icon == null
        ? FilledButton(
            key: key,
            focusNode: focusNode,
            onPressed: onPressed,
            style: style,
            child: label,
          )
        : FilledButton.icon(
            key: key,
            focusNode: focusNode,
            onPressed: onPressed,
            style: style,
            icon: Icon(icon),
            label: label,
          );
  }
  final style = OutlinedButton.styleFrom(minimumSize: minimumSize);
  return icon == null
      ? OutlinedButton(
          key: key,
          focusNode: focusNode,
          onPressed: onPressed,
          style: style,
          child: label,
        )
      : OutlinedButton.icon(
          key: key,
          focusNode: focusNode,
          onPressed: onPressed,
          style: style,
          icon: Icon(icon),
          label: label,
        );
}
