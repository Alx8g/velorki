import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'covering_sheets.g.dart';

/// How many modal sheets are open over a map tab right now.
///
/// While any is, the tab on screen lowers its own sheet out from behind
/// them, and brings it back to where it was once the last one has closed;
/// see `AdaptiveDockingSheet.collapseWhenCovered`. Sheets open through
/// [coverTabSheet], which counts them.
@Riverpod(keepAlive: true)
class CoveringSheets extends _$CoveringSheets {
  @override
  int build() => 0;

  /// A covering sheet opens.
  void opened() {
    if (!ref.mounted) return;
    state = state + 1;
  }

  /// A covering sheet has closed.
  void closed() {
    if (!ref.mounted || state == 0) return;
    state = state - 1;
  }
}

/// How many of the [CoveringSheets] also cover the tab's sheet on a phone
/// turned sideways, where a modal sheet comes up from the bottom beside the
/// tab's sheet and the tab's sheet stays: those that come out from the
/// rail's side over it, as the AI's card does.
@Riverpod(keepAlive: true)
class SidewaysCoveringSheets extends _$SidewaysCoveringSheets {
  @override
  int build() => 0;

  /// A covering sheet opens.
  void opened() {
    if (!ref.mounted) return;
    state = state + 1;
  }

  /// A covering sheet has closed.
  void closed() {
    if (!ref.mounted || state == 0) return;
    state = state - 1;
  }
}

/// Opens a modal sheet over a map tab with [open] (a `showModalBottomSheet`
/// on the root navigator) and counts it in [coveringSheetsProvider] until
/// it has closed, however it closes; answers what [open] answers. With
/// [sideways] it is counted in [sidewaysCoveringSheetsProvider] too.
Future<T> coverTabSheet<T>(
  BuildContext context,
  Future<T> Function() open, {
  bool sideways = false,
}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final sheets = container.read(coveringSheetsProvider.notifier);
  final turned = sideways
      ? container.read(sidewaysCoveringSheetsProvider.notifier)
      : null;
  sheets.opened();
  turned?.opened();
  try {
    return await open();
  } finally {
    turned?.closed();
    sheets.closed();
  }
}
