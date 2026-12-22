import 'package:flutter/material.dart';

/// Global messenger so non-widget code (services, helpers) can show
/// user feedback without a BuildContext.
final GlobalKey<ScaffoldMessengerState> rootScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

/// Shows a snackbar on the root scaffold messenger, if one is mounted.
void showAppSnackBar(String message) {
  rootScaffoldMessengerKey.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}
