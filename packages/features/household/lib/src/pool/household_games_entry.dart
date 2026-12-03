import 'dart:async';

import 'package:flutter/material.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/sync/household_game_pool_sync.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';
import 'package:observability/observability.dart';
import 'package:ui/ui.dart';

/// The household screen's way to the household's game pool (#492): a
/// "Games" row saying how many games it holds, as this device last read it.
/// [onOpen] opens the game pool page.
///
/// ## When it reads
///
/// Showing the entry starts a pass through [sync], as the household's events
/// section does on the same screen, so the count is the server's by the time
/// the user looks, with no visit to the page. The page starts one on its open
/// too, which joins this one while it runs. Nothing else does: coming back
/// to the household screen reads nothing, since the page the entry opens has
/// just read the game pool, and a sharing change that lands asks the sync
/// for its own pass (#493). Without a [sync] it shows the cache and reads
/// nothing.
///
/// ## What it says
///
/// The count is the cached copy's, and it follows the cache as each pass
/// lands. Before this device has read the game pool, while that first read
/// runs, after it failed, or after a read found the household gone, which
/// clears the copy, it says "Not loaded yet". While the last read of a held
/// copy failed, a second line says the count may be out of date, in the
/// household screen's own words; the shell's offline strip says whether the
/// device is offline.
///
/// [householdId], [repository] and [sync] are read once, when the entry is
/// first built, and so is the pass started then: a host keys it on them
/// instead, so that new ones build a new entry with its own pass.
class HouseholdGamesEntry extends StatefulWidget {
  const HouseholdGamesEntry({
    required this.householdId,
    required this.repository,
    required this.onOpen,
    this.sync,
    super.key,
  });

  /// Key on the entry's row.
  static const Key entryKey = Key('household_games.entry');

  final String householdId;

  /// The user-session game pool cache. Read-only here.
  final HouseholdGamePoolRepository repository;

  /// Reads the household's game pool when the entry is shown, and says
  /// whether its last read failed, or null where this composition reads
  /// none.
  final HouseholdGamePoolSync? sync;

  /// Opens the game pool page.
  final VoidCallback onOpen;

  @override
  State<HouseholdGamesEntry> createState() => _HouseholdGamesEntryState();
}

class _HouseholdGamesEntryState extends State<HouseholdGamesEntry> {
  static final _logger = BgeLogger('bge.household.games_entry');

  StreamSubscription<List<GamePoolGame>?>? _games;
  StreamSubscription<Hydration>? _hydration;

  /// Whether the cache has answered.
  bool _answered = false;

  /// How many games the cached copy holds, or null for no copy.
  int? _count;

  /// Whether the last read failed.
  bool _stale = false;

  @override
  void initState() {
    super.initState();
    _games = widget.repository.watchGamePool(widget.householdId).listen(
      (games) {
        if (!mounted) return;
        setState(() {
          _answered = true;
          _count = games?.length;
        });
      },
      // The entry stays, saying nothing of the count: the page it opens
      // says what went wrong.
      onError: (Object error, StackTrace stackTrace) => _logger.warn(
        'Game pool count read failed',
        error: error,
        stackTrace: stackTrace,
      ),
    );
    _hydration = widget.sync?.watch(widget.householdId).listen(
      (reading) {
        if (!mounted || reading.lastPassFailed == _stale) return;
        setState(() => _stale = reading.lastPassFailed);
      },
      // Nothing errors this stream today. If something does, the stale
      // line is what is lost, not the count it annotates, and nothing
      // escapes to the crash prompt.
      onError: (Object error, StackTrace stackTrace) => _logger.warn(
        'Game pool refresh status stream failed',
        error: error,
        stackTrace: stackTrace,
      ),
    );
    // Never throws: a failed pass reports through the status watched above.
    unawaited(widget.sync?.refresh(widget.householdId));
  }

  @override
  void dispose() {
    unawaited(_games?.cancel());
    unawaited(_hydration?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final count = _count;
    final subtitle = !_answered
        ? null
        : count == null
        ? Text(l10n.householdGamesNotLoaded)
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(l10n.householdGamesCount(count)),
              if (_stale) Text(l10n.householdDetailRefreshFailed),
            ],
          );

    return BgeRowFocusRing(
      outsideSides: true,
      builder: (context, row) => ListTile(
        key: HouseholdGamesEntry.entryKey,
        focusNode: row.focusNode,
        onFocusChange: row.onFocusChange,
        focusColor: row.focusColor,
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.casino_outlined),
        title: Text(l10n.householdGamesEntry),
        subtitle: subtitle,
        trailing: const Icon(Icons.chevron_right),
        onTap: row.onTap(widget.onOpen),
      ),
    );
  }
}
