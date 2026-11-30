import 'package:game_collection/src/sync/game_collection_hydrate_installer.dart';
import 'package:game_collection/src/sync/game_collection_hydration_status.dart';
import 'package:game_collection/src/sync/game_collection_refresher.dart';
import 'package:hydration/hydration.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/portability.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart';

/// Exports the signed-in user's game collection as a data-export category
/// (#48).
///
/// Reads the local cache, so it works offline. [UserDataExport.confirmed]
/// says whether a hydrate pass inside the collection's staleness window
/// ([GameCollectionHydrateInstaller.staleAfter]) reached the server: without
/// one the entries are this device's copy.
///
/// ## What an entry holds
///
/// An entry carries `quantity`, and `copies`: the copies the user owns, as
/// `watchCopies` shows them, each with its edition, condition, acquisition,
/// price paid, current value and note. A copy removed or taken back is not
/// exported. A field the user has not given is an explicit `null`, and so is
/// one this build cannot read, such as a condition or a date a newer server
/// writes, so `null` does not always mean the user gave nothing. A copy with
/// no edition has `release: null`. Enum values and dates are the wire's text,
/// as `medium` already is, and money is `{amount, currency}` with the amount
/// in the currency's smallest unit. The bundle's `schemaVersion` versions the
/// bundle's format, not this category's, so it did not change (#1134).
///
/// The entries come from one read, and each entry's copies from one read of
/// their own after it. That is not one snapshot: a copy can land or go
/// between the two, so an entry can list more or fewer copies than its
/// `quantity`, and an entry removed between them is exported with its old
/// quantity and no copies. A cache from before copies were, or a row a
/// hydrate pass skipped because it holds a change not yet sent, can also list
/// fewer. Nothing is logged: a price, value, source, date or note is the
/// owner's.
///
/// ## Confirmed
///
/// A pass that reached the server says only that the rows were read from it.
/// An entry that lists fewer owned copies than its `quantity` was not, so
/// one such entry leaves the whole export unconfirmed, whatever the last
/// pass says.
///
/// ## Before the read
///
/// A pass that is running is waited for. A last pass that has aged out of
/// the window is no answer for now, since another device may have changed
/// the collection since, so the export asks for a new one first, as
/// `refresh` does. Either wait ends after [passWait]: a pass still running
/// then leaves the export unconfirmed, and the screen offers to try again.
class GameCollectionExporter implements UserDataExporter {
  /// [passWait] is how long an export waits for a hydrate pass.
  const GameCollectionExporter({this.passWait = defaultPassWait});

  /// How long an export waits for a hydrate pass before it reads the cache
  /// as it is. A pass after a recent one usually reads only what changed
  /// since, in one request; one still running after this is on a network
  /// slow enough that the user is better offered this device's copy.
  static const Duration defaultPassWait = Duration(seconds: 20);

  /// The ARB key of the category's display name, [categoryNameKey].
  static const String nameLabelKey = 'collectionExportName';

  /// The ARB key of the category's description, [descriptionKey].
  static const String descriptionLabelKey = 'collectionExportDescription';

  /// See [defaultPassWait].
  final Duration passWait;

  @override
  String get key => 'gameCollection';

  @override
  String get categoryNameKey => nameLabelKey;

  @override
  String get descriptionKey => descriptionLabelKey;

  @override
  Future<UserDataExport?> export(
    ActiveServer server, {
    bool refresh = false,
  }) async {
    final container = server.container;
    final repository = _lookup<GameCollectionRepository>(container);
    if (repository == null) return null;

    final status = _lookup<GameCollectionHydrationStatus>(container);
    final refresher = _lookup<GameCollectionRefresher>(container);

    final Future<void>? pass;
    if (refresher != null && (refresh || _agedOut(status))) {
      // Joins a pass already running rather than starting a second.
      pass = refresher.refresh();
    } else if (status != null && status.state == HydrationState.running) {
      // A stream that closes first (the session ended mid-pass) ends the
      // wait; the read below then reports what the repository makes of it.
      pass = status
          .watch()
          .firstWhere(
            (reading) => reading.state != HydrationState.running,
            orElse: () => const Hydration(),
          )
          .then((_) {});
    } else {
      pass = null;
    }
    // A pass the wait gives up on goes on, and lands in the cache as usual.
    var gaveUp = false;
    await pass?.timeout(passWait, onTimeout: () => gaveUp = true);

    // Decided before the read, from the status as it stands: a pass marks
    // the status only once its rows are written, so rows read after a
    // `refreshed` are at least as new as that pass. A pass that lands
    // during the read could not vouch for rows read before it. One that
    // starts during the read does not undo the one that already landed.
    // A pass given up on is unconfirmed, and so is one still running or
    // closed mid-pass, which reads `running`. So is a last pass that aged
    // out with no refresher to run another.
    final confirmed =
        !gaveUp &&
        status != null &&
        status.state == HydrationState.refreshed &&
        !_agedOut(status);
    final items = await repository.watchCollectionListItems().first;
    // One read per entry, in turn: a collection is a few hundred entries at
    // most, and each read is a local query. A read that fails, or a stream
    // that closes without a value, fails the export: an entry exported with
    // its copies missing would read as an entry with none.
    final entries = <Map<String, Object?>>[];
    var complete = true;
    for (final item in items) {
      final copies = [
        for (final copy in await repository.watchCopies(item.entry.id).first)
          if (copy.isOwned) copy,
      ];
      if (copies.length < item.entry.quantity) complete = false;
      entries.add(_entry(item, copies));
    }
    return UserDataExport(
      {'entries': entries},
      confirmed: confirmed && complete,
    );
  }

  /// Whether the last pass landed rows longer ago than the collection's
  /// window. `failed` and `idle` are unconfirmed by state already, and the
  /// screen offers their retry.
  bool _agedOut(GameCollectionHydrationStatus? status) =>
      status != null &&
      status.state == HydrationState.refreshed &&
      status.isStaleAfter(GameCollectionHydrateInstaller.staleAfter);

  /// Not `tryGet`: that reads a throwing factory as absent, and an export
  /// must fail rather than leave a category out. `isRegistered` sees through
  /// a user-scope view to its parent, as `get` does.
  T? _lookup<T extends Object>(DependencyContainer container) =>
      container.isRegistered<T>() ? container.get<T>() : null;

  Map<String, Object?> _entry(
    GameCollectionListItem item,
    List<CollectionCopy> copies,
  ) {
    final entry = item.entry;
    return {
      'gameId': item.gameId,
      'platformGameId': entry.platformGameId,
      'title': item.title,
      'platformName': item.platformName,
      'medium': entry.medium.toWire(),
      'quantity': entry.quantity,
      'copies': [for (final copy in copies) _copy(copy)],
      'rating': entry.rating,
      'comment': entry.comment,
      'playAgain': entry.playAgain,
      'favorite': entry.favorite,
      'playCount': entry.playCount,
      'lastPlayed': entry.lastPlayed?.toUtc().toIso8601String(),
      'createdAt': entry.createdAt.toUtc().toIso8601String(),
      'updatedAt': entry.updatedAt.toUtc().toIso8601String(),
    };
  }

  /// A copy as the user owns it, with a field the owner has not given, or
  /// this build cannot read, as an explicit `null`. Enums and dates use their
  /// wire text, as the server carries them, and an amount is its integer in
  /// the currency's smallest unit with the code beside it. A copy the user no
  /// longer owns is not in `watchCopies`, so is not here.
  Map<String, Object?> _copy(CollectionCopy copy) {
    final release = copy.release;
    return {
      'id': copy.id,
      'release': release == null
          ? null
          : {
              'id': release.id,
              'editionName': release.editionName,
              'releaseYear': release.releaseYear,
            },
      'condition': copy.condition?.toWire(),
      'acquiredOn': copy.acquiredOn?.toWire(),
      'acquiredFrom': copy.acquiredFrom,
      'pricePaid': _money(copy.pricePaid),
      'currentValue': _money(copy.currentValue),
      'note': copy.note,
      'createdAt': copy.createdAt?.toUtc().toIso8601String(),
    };
  }

  Map<String, Object?>? _money(Money? money) => money == null
      ? null
      : {'amount': money.amount, 'currency': money.currency};
}
