import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:game_collection/l10n/game_collection_localizations.dart';
import 'package:game_collection/src/copies/add_copy_bloc.dart';
import 'package:game_collection/src/copies/copy_bloc.dart';
import 'package:game_collection/src/copies/copy_event.dart';
import 'package:game_collection/src/copies/copy_form.dart';
import 'package:game_collection/src/copies/copy_state.dart';
import 'package:game_collection/src/copies/money_field.dart';
import 'package:game_collection/src/sync/collection_sync.dart';
import 'package:game_collection/src/values/money_format.dart';
import 'package:interfaces/orchestration.dart';
import 'package:interfaces/repositories.dart';
import 'package:interfaces/sync.dart';
import 'package:models/domain.dart';
import 'package:ui/ui.dart';

/// Opens the sheet that adds a copy to the entry [entryId] over [context]
/// (#1134), of the game [title] on [medium].
///
/// A queued write, so it works with no connection, and nothing has to be filled
/// in. The sheet closes once the copy is in the collection, and a SnackBar on
/// [context]'s `ScaffoldMessenger` says what became of its send. It can be
/// dismissed while the copy is being added. The add goes on, and is said once
/// it settles, a failure too, which has no sheet left to show it. Nothing is
/// said once [session] has ended (#694).
///
/// Completes as the sheet closes, without waiting for such an add.
///
/// The sheet opens once the currency to start in has been read. [canOpen] is
/// asked then, and nothing opens on a no, as where the entry is being removed
/// by then. Nor does it over another route.
///
/// [repository] and [sender] must be the active session's, resolved at the
/// press, and [session] the lease of that same session.
Future<void> showAddCopySheet(
  BuildContext context, {
  required GameCollectionRepository repository,
  required SyncOperationSender sender,
  required SessionLease session,
  required String entryId,
  required String title,
  required GameMedium medium,
  bool Function()? canOpen,
}) async {
  // Taken now: the sheet's own context is gone by the time the add settles.
  final messenger = SessionMessenger(sessionIsLive: () => session.isLive)
    ..attach(context);
  final l10n = GameCollectionLocalizations.of(context);
  final currencies = await _currencies(context, repository);
  if (!context.mounted || anyRouteOver(context)) return;
  if (canOpen != null && !canOpen()) return;
  // Held here rather than by the sheet, so an add still running when the sheet
  // is dismissed settles and says so.
  final bloc = AddCopyBloc(
    repository: repository,
    sender: sender,
    entryId: entryId,
  );
  String? outcomeOf(AddCopyState state) => switch (state.sync) {
    CollectionSync.synced => l10n.addToCollectionCopiesAdded(title, 1),
    CollectionSync.queued => l10n.addCopyQueued(title),
    CollectionSync.refused => l10n.addCopyRefused(title),
    null when state.status == AddCopyStatus.gone => l10n.addCopyDismissedGone(
      title,
    ),
    null => l10n.addCopyDismissedFailed(title),
  };
  try {
    await _openSheet(
      context,
      label: l10n.addCopyTitle(title),
      sheet: BlocProvider<AddCopyBloc>.value(
        value: bloc,
        child: _AddCopySheet(
          title: title,
          medium: medium,
          currencies: currencies,
          latestToday: repository.latestToday,
        ),
      ),
    );
  } finally {
    // A failure the sheet showed was seen before it was dismissed.
    if (bloc.state.status == AddCopyStatus.added) {
      messenger.say(outcomeOf(bloc.state));
    }
    // Not awaited: another copy can be added while this one is on its way.
    unawaited(
      closeWhenSettled<AddCopyState>(
        current: bloc.state,
        states: bloc.stream,
        underWay: (state) => state.status == AddCopyStatus.submitting,
        outcomeOf: outcomeOf,
        say: messenger.say,
        close: bloc.close,
      ),
    );
  }
}

/// Opens the sheet that edits the copy [bloc] shows over [context] (#1134).
///
/// A direct write: the sheet's Save needs a connection, and what was typed is
/// kept until the server has it. The sheet starts from the copy as it is when
/// this is called, and never takes the values of a later one: what the user is
/// typing isn't replaced under them. Nothing opens while [bloc] has no copy to
/// show, or once its removal has begun, which can be while the currency to
/// start in is read: the page is about to close, and an edit would not be sent.
///
/// It closes itself when the save lands, and when the server has no such copy
/// any more, which the page beneath says. [bloc] belongs to the caller, who
/// says what became of a save whose sheet was dismissed meanwhile.
/// [repository] is the one [bloc] reads.
Future<void> showEditCopySheet(
  BuildContext context, {
  required CopyBloc bloc,
  required GameCollectionRepository repository,
}) async {
  final currencies = await _currencies(context, repository);
  if (!context.mounted || anyRouteOver(context)) return;
  final CopyState(:view, :copy, :item, :action) = bloc.state;
  if (view != CopyView.ready || copy == null || item == null) return;
  if (action == CopyAction.removing || action == CopyAction.removed) return;
  await _openSheet(
    context,
    label: GameCollectionLocalizations.of(context).editCopyTitle(item.title),
    sheet: BlocProvider<CopyBloc>.value(
      value: bloc,
      child: _EditCopySheet(
        base: copy,
        title: item.title,
        medium: item.entry.medium,
        currencies: currencies,
        latestToday: repository.latestToday,
      ),
    ),
  );
}

/// The currencies to offer first: the one a new amount starts in, and the
/// device's own.
Future<List<String>> _currencies(
  BuildContext context,
  GameCollectionRepository repository,
) async {
  final device = View.of(
    context,
  ).platformDispatcher.locale.toLanguageTag();
  final first = await newAmountCurrency(repository, deviceLocale: device);
  return [first, ?localCurrency(device)];
}

/// Opens [sheet] as a pop-up, which [label], the heading it shows, names to
/// a screen reader on every platform (#762).
Future<void> _openSheet(
  BuildContext context, {
  required String label,
  required Widget sheet,
}) => showBgePopup<void>(
  context,
  semanticLabel: label,
  builder: (_) => sheet,
);

/// Closes the sheet round [child] once [landed] says what it was for is done:
/// at once, or where something covers the sheet, once that has gone. A sheet on
/// its way out is still mounted, and is left to it: pop takes whichever route
/// is on top.
class _ClosesOnceLanded extends StatefulWidget {
  const _ClosesOnceLanded({required this.landed, required this.child});

  final bool landed;
  final Widget child;

  @override
  State<_ClosesOnceLanded> createState() => _ClosesOnceLandedState();
}

class _ClosesOnceLandedState extends State<_ClosesOnceLanded> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _closeIfLanded();
  }

  @override
  void didUpdateWidget(_ClosesOnceLanded oldWidget) {
    super.didUpdateWidget(oldWidget);
    _closeIfLanded();
  }

  void _closeIfLanded() {
    if (!widget.landed) return;
    // Not while the tree is being built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Where the sheet is covered, asking leaves a dependency, by which this
      // hears of what covers it going.
      if (!mounted || !(ModalRoute.isCurrentOf(context) ?? true)) return;
      Navigator.of(context).pop();
    }, debugLabel: 'CopyFormSheet.close');
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _AddCopySheet extends StatelessWidget {
  const _AddCopySheet({
    required this.title,
    required this.medium,
    required this.currencies,
    required this.latestToday,
  });

  final String title;
  final GameMedium medium;
  final List<String> currencies;
  final PartialDate Function() latestToday;

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);

    return BlocBuilder<AddCopyBloc, AddCopyState>(
      builder: (context, state) => _ClosesOnceLanded(
        landed: state.status == AddCopyStatus.added,
        child: CopyForm(
          title: l10n.addCopyTitle(title),
          intro: l10n.addCopyIntro,
          medium: medium,
          locale: l10n.localeName,
          currencies: currencies,
          latestToday: latestToday,
          submitLabel: l10n.addCopySubmit,
          progressLabel: l10n.addToCollectionInProgress,
          busy:
              state.status == AddCopyStatus.submitting ||
              state.status == AddCopyStatus.added,
          failure: switch (state.status) {
            AddCopyStatus.full => BgeFormFailure(
              key: CopyForm.failureKey,
              title: l10n.addCopyFailedTitle,
              message: l10n.addToCollectionCopiesFull(
                state.held,
                GameCollectionRepository.maxCopies,
              ),
            ),
            AddCopyStatus.failed => BgeFormFailure(
              key: CopyForm.failureKey,
              title: l10n.addCopyFailedTitle,
              message: l10n.addToCollectionFailedBody,
            ),
            // Trying again can't work, so it isn't asked for.
            AddCopyStatus.gone => BgeFormFailure(
              key: CopyForm.failureKey,
              title: l10n.addCopyFailedTitle,
              message: l10n.editCollectionFailedGoneBody,
            ),
            AddCopyStatus.editing ||
            AddCopyStatus.submitting ||
            AddCopyStatus.added => null,
          },
          onSubmit: (draft) =>
              context.read<AddCopyBloc>().add(AddCopySubmitted(draft)),
          onEdited: () =>
              context.read<AddCopyBloc>().add(const AddCopyEdited()),
        ),
      ),
    );
  }
}

class _EditCopySheet extends StatefulWidget {
  const _EditCopySheet({
    required this.base,
    required this.title,
    required this.medium,
    required this.currencies,
    required this.latestToday,
  });

  /// The copy the sheet opened on, which the form starts from and the submit
  /// is judged by.
  final CollectionCopy base;

  final String title;
  final GameMedium medium;
  final List<String> currencies;
  final PartialDate Function() latestToday;

  @override
  State<_EditCopySheet> createState() => _EditCopySheetState();
}

class _EditCopySheetState extends State<_EditCopySheet> {
  final GlobalKey<CopyFormState> _form = GlobalKey();

  /// Whether this sheet has submitted since it opened or since the form was
  /// last edited. A failure is shown only then: one the bloc still holds from
  /// an earlier sheet isn't about this one.
  bool _submitted = false;

  /// Whether the last refusal shows at a field, and so in no banner.
  bool _atField = false;

  /// What this sheet sent in saves whose answers were lost. The server may hold
  /// any of it, so each later save says what these are by then, changed from
  /// [_EditCopySheet.base] or not.
  final Set<CopyField> _unsure = {};

  /// Whether what the sheet was for is done: saved, or the copy is gone.
  bool _landed = false;

  CopyBloc get _bloc => context.read<CopyBloc>();

  void _submit(CopyDraft draft) {
    setState(() {
      _submitted = true;
      _atField = false;
    });
    _bloc.add(
      CopyEditSubmitted(
        base: widget.base,
        draft: draft,
        resend: Set.of(_unsure),
      ),
    );
  }

  void _edited() {
    if (_submitted) setState(() => _submitted = false);
  }

  void _onAction(BuildContext context, CopyState state) {
    // On its way out: the page beneath says it.
    if (ModalRoute.isActiveOf(context) == false) return;
    switch (state.action) {
      case CopyAction.saved:
        setState(() => _landed = true);
      case CopyAction.saveFailed when _submitted:
        _onFailed(context, state.failure!, state.sent);
      case CopyAction.saveFailed ||
          CopyAction.idle ||
          CopyAction.saving ||
          // No removal is under way while the sheet is up: it opens over
          // none, and covers the button that asks for one.
          CopyAction.removing ||
          CopyAction.removed ||
          CopyAction.removeFailed:
        break;
    }
  }

  void _onFailed(
    BuildContext context,
    CopyEditFailure failure,
    Set<CopyField> sent,
  ) {
    if (failure == CopyEditFailure.gone) {
      return setState(() => _landed = true);
    }
    if (failure == CopyEditFailure.failed) _unsure.addAll(sent);
    final atField = _form.currentState!.refuse(
      failure,
      sent: sent,
      focus: ModalRoute.isCurrentOf(context) ?? true,
    );
    setState(() => _atField = atField);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = GameCollectionLocalizations.of(context);

    return BlocConsumer<CopyBloc, CopyState>(
      listenWhen: (previous, current) => previous.action != current.action,
      listener: _onAction,
      buildWhen: (previous, current) => previous.action != current.action,
      builder: (context, state) => _ClosesOnceLanded(
        landed: _landed,
        child: CopyForm(
          key: _form,
          title: l10n.editCopyTitle(widget.title),
          base: widget.base,
          medium: widget.medium,
          locale: l10n.localeName,
          currencies: widget.currencies,
          latestToday: widget.latestToday,
          submitLabel: l10n.editCollectionSubmit,
          progressLabel: l10n.editCollectionInProgress,
          onlineOnly: true,
          busy: state.action == CopyAction.saving || _landed,
          failure:
              state.action == CopyAction.saveFailed && _submitted && !_atField
              ? _failure(l10n, state.failure!)
              : null,
          onSubmit: _submit,
          onEdited: _edited,
        ),
      ),
    );
  }

  static BgeFormFailure? _failure(
    GameCollectionLocalizations l10n,
    CopyEditFailure failure,
  ) {
    final message = switch (failure) {
      // The page beneath says it.
      CopyEditFailure.gone => null,
      CopyEditFailure.failed => l10n.editCopyFailedBody,
      CopyEditFailure.rejected ||
      // Where no field could show them.
      CopyEditFailure.dateInFuture ||
      CopyEditFailure.dateOrder ||
      CopyEditFailure.currencyUnknown => l10n.editCopyRejectedBody,
    };
    return message == null
        ? null
        : BgeFormFailure(
            key: CopyForm.failureKey,
            title: l10n.editCollectionFailedTitle,
            message: message,
          );
  }
}
