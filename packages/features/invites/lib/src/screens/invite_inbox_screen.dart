import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:invites/l10n/invites_localizations.dart';
import 'package:invites/src/bloc/invite_inbox_bloc.dart';
import 'package:invites/src/bloc/invite_inbox_event.dart';
import 'package:invites/src/bloc/invite_inbox_state.dart';
import 'package:invites/src/invite_answer.dart';
import 'package:invites/src/invite_answer_message.dart';
import 'package:invites/src/invite_role_label.dart';
import 'package:invites/src/invites/invite_expiry_line.dart';
import 'package:invites/src/widgets/invite_busy_indicator.dart';
import 'package:invites/src/widgets/invite_outcome_focus.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// The invites sent to the current user (#455, #454, #511): accept one to
/// join its household or attend its event, or decline it. An invite of a
/// kind this app doesn't know shows too, and can only be declined.
///
/// Online-only, read from the server when the screen opens. Decoupled from
/// DI and from the household and event features: the caller resolves the
/// per-server [PartyInviteRemoteDataSource], brings what an accept joined
/// onto the device through [onAccepted], and owns the routes to a household
/// through [onOpenHousehold], to an event through [onOpenEvent], and to the
/// invites the user sent through [onOpenSent].
class InviteInboxScreen extends StatelessWidget {
  const InviteInboxScreen({
    required this.remote,
    this.onAccepted,
    this.onOpenHousehold,
    this.onOpenEvent,
    this.onOpenSent,
    super.key,
  });

  static const Key loadingKey = Key('invite_inbox.loading');
  static const Key emptyKey = Key('invite_inbox.empty');
  static const Key failedKey = Key('invite_inbox.failed');
  static const Key moreKey = Key('invite_inbox.more');
  static const Key outcomeKey = Key('invite_inbox.outcome');
  static const Key openHouseholdKey = Key('invite_inbox.open_household');
  static const Key openEventKey = Key('invite_inbox.open_event');
  static const Key declineConfirmKey = Key('invite_inbox.decline_confirm');

  /// The app-bar action that opens the invites the user sent.
  static const Key sentKey = Key('invite_inbox.sent');

  /// The empty inbox's link to the invites the user sent.
  static const Key sentLinkKey = Key('invite_inbox.sent_link');

  /// Per-row keys.
  ///
  /// [rowKey] is held by the wrapper [BgeKeyedSliverList] puts around each
  /// row, not by the row, so a finder by it reaches the whole row (#549).
  static Key rowKey(String inviteId) => Key('invite_inbox.row_$inviteId');
  static Key acceptKey(String inviteId) => Key('invite_inbox.accept_$inviteId');
  static Key declineKey(String inviteId) =>
      Key('invite_inbox.decline_$inviteId');

  final PartyInviteRemoteDataSource remote;

  /// Brings what an accept joined onto the device: the household, or the
  /// event. Null where this composition runs no such pass; it then arrives
  /// with the next pass that does.
  final Future<void> Function(InviteAcceptance accepted)? onAccepted;

  /// Opens a household just joined. Null offers no such button.
  final void Function(BuildContext context, String householdId)?
  onOpenHousehold;

  /// Opens an event whose invite was just accepted. Null offers no such
  /// button.
  final void Function(BuildContext context, String eventId)? onOpenEvent;

  /// Opens the invites the user sent (#487). Null offers no way there.
  final void Function(BuildContext context)? onOpenSent;

  @override
  Widget build(BuildContext context) => BlocProvider<InviteInboxBloc>(
    create: (_) =>
        InviteInboxBloc(remote: remote, onAccepted: onAccepted)
          ..add(const InviteInboxLoadRequested()),
    child: _InviteInboxView(
      onOpenHousehold: onOpenHousehold,
      onOpenEvent: onOpenEvent,
      onOpenSent: onOpenSent,
    ),
  );
}

/// What [context] is to, as a row and its outcome name it: the household's
/// name or the event's title, or the kind when the row names neither.
String _contextName(InvitesLocalizations l10n, InviteContext context) =>
    switch (context) {
      HouseholdInviteContext(:final householdName) =>
        householdName ?? l10n.inviteInboxUnknownHousehold,
      EventInviteContext(:final eventTitle) =>
        eventTitle ?? l10n.inviteInboxEventRowTitle,
      UnknownInviteContext() => l10n.inviteInboxUnknownRowTitle,
    };

class _InviteInboxView extends StatefulWidget {
  const _InviteInboxView({
    this.onOpenHousehold,
    this.onOpenEvent,
    this.onOpenSent,
  });

  final void Function(BuildContext context, String householdId)?
  onOpenHousehold;
  final void Function(BuildContext context, String eventId)? onOpenEvent;
  final void Function(BuildContext context)? onOpenSent;

  @override
  State<_InviteInboxView> createState() => _InviteInboxViewState();
}

class _InviteInboxViewState extends State<_InviteInboxView>
    with InviteOutcomeFocus {
  @override
  String get focusLabel => 'InviteInboxScreen';

  void _onState(BuildContext context, InviteInboxState state) {
    if (state is InviteInboxReady && state.outcome != null) {
      handRowFocusOn<_InboxRow>();
    }
  }

  void _dismissOutcome(InviteInboxBloc bloc) {
    handDismissFocusOn(
      shows: () => switch (bloc.state) {
        InviteInboxReady(:final outcome) => outcome != null,
        _ => false,
      },
    );
    bloc.add(const InviteInboxOutcomeDismissed());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = InvitesLocalizations.of(context);

    return BlocConsumer<InviteInboxBloc, InviteInboxState>(
      listener: _onState,
      builder: (context, state) {
        final bloc = context.read<InviteInboxBloc>();
        final ready = state is InviteInboxReady ? state : null;
        final tokens = BgeTokens.of(context);
        final openSent = widget.onOpenSent;

        return BgePage.slivers(
          title: Focus(
            focusNode: headingFocus,
            child: Text(l10n.inviteInboxTitle),
          ),
          width: BgePageWidth.pane,
          semanticChildCount: ready == null || ready.invites.isEmpty
              ? null
              : ready.invites.length,
          actions: [
            if (openSent != null)
              IconButton(
                key: InviteInboxScreen.sentKey,
                icon: const Icon(Icons.outbox_outlined),
                tooltip: l10n.sentInvitesTitle,
                onPressed: () => openSent(context),
              ),
          ],
          slivers: [
            if (ready?.outcome case final outcome?)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(bottom: tokens.spaceMd),
                  child: _OutcomeBanner(
                    outcome: outcome,
                    onOpenHousehold: widget.onOpenHousehold,
                    onOpenEvent: widget.onOpenEvent,
                    dismissFocus: dismissFocus,
                    onDismiss: () => _dismissOutcome(bloc),
                  ),
                ),
              ),
            switch (state) {
              InviteInboxLoading() => BgeStateSliver(
                child: BgeLoadingState(
                  key: InviteInboxScreen.loadingKey,
                  label: l10n.inviteInboxLoading,
                ),
              ),
              InviteInboxFailed() => BgeStateSliver(
                child: BgeErrorState(
                  key: InviteInboxScreen.failedKey,
                  icon: Icons.cloud_off_outlined,
                  title: l10n.inviteInboxFailed,
                  body: l10n.invitesFailedBody,
                  retryLabel: l10n.invitesRetry,
                  onRetry: () => bloc.add(const InviteInboxLoadRequested()),
                ),
              ),
              InviteInboxReady(:final invites) when invites.isEmpty =>
                BgeStateSliver(
                  child: BgeEmptyState(
                    key: InviteInboxScreen.emptyKey,
                    icon: Icons.mail_outline,
                    title: l10n.inviteInboxEmpty,
                    action: openSent == null
                        ? null
                        : TextButton(
                            key: InviteInboxScreen.sentLinkKey,
                            onPressed: () => openSent(context),
                            child: Text(l10n.inviteInboxSentLink),
                          ),
                  ),
                ),
              final InviteInboxReady ready => BgeKeyedSliverList<PartyInvite>(
                items: ready.invites,
                keyOf: (invite) => InviteInboxScreen.rowKey(invite.id),
                itemBuilder: (context, invite) => _InboxRow(
                  invite: invite,
                  busy: ready.busy.contains(invite.id),
                ),
              ),
            },
            if (ready != null && ready.hasMore)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: tokens.spaceMd),
                  child: Center(
                    child: OutlinedButton(
                      key: InviteInboxScreen.moreKey,
                      onPressed: ready.loadingMore
                          ? null
                          : () => bloc.add(const InviteInboxMoreRequested()),
                      child: Text(l10n.invitesMore),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _InboxRow extends StatelessWidget {
  const _InboxRow({required this.invite, required this.busy});

  final PartyInvite invite;
  final bool busy;

  /// Declining asks first: it cannot be taken back, and joining later takes
  /// a new invite. Accepting does not ask: it is what the invite is for.
  Future<void> _decline(BuildContext context) async {
    final l10n = InvitesLocalizations.of(context);
    // Read before the dialog opens: a reload meanwhile can take this row,
    // and its context, off the screen.
    final bloc = context.read<InviteInboxBloc>();
    final title = l10n.inviteInboxDeclineConfirmTitle;
    final confirmed = await showBgeDialog<bool>(
      context,
      semanticLabel: title,
      builder: (dialogContext) => AlertDialog(
        semanticLabel: title,
        title: Text(title),
        content: Text(l10n.inviteInboxDeclineConfirmBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.inviteCancel),
          ),
          TextButton(
            key: InviteInboxScreen.declineConfirmKey,
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.inviteInboxDecline),
          ),
        ],
      ),
    );
    if ((confirmed ?? false) && !bloc.isClosed) {
      bloc.add(InviteInboxAnswerRequested(InviteAnswer.decline, invite.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = InvitesLocalizations.of(context);
    final theme = Theme.of(context);
    final tokens = BgeTokens.of(context);
    final role = inviteRoleLabel(l10n, invite.context);
    final message = invite.message;
    final expiry = inviteExpiryLine(
      l10n,
      status: invite.status,
      expiresAt: invite.expiresAt,
    );
    final answers = inviteAnswersFor(invite.context);
    final offline = BgeConnectivityScope.offlineOf(context);

    return BgeOutlinedRow(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ListTile(
            title: Text(_contextName(l10n, invite.context)),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (role != null) Text(role),
                Text(l10n.inviteFrom(invite.inviter.label)),
                if (expiry != null) Text(expiry),
                if (message != null) ...[
                  const BgeGap.xs(),
                  Text(
                    message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ],
            ),
            trailing: busy ? const InviteBusyIndicator() : null,
          ),
          Padding(
            padding: EdgeInsetsDirectional.only(
              start: tokens.spaceMd,
              end: tokens.spaceMd,
              bottom: tokens.spaceSm,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: tokens.spaceXs,
              children: [
                Wrap(
                  spacing: tokens.spaceSm,
                  runSpacing: tokens.spaceSm,
                  children: [
                    // Both are direct writes, so they wait for a connection
                    // (#49). Each carries the reason; the pair shows it once.
                    // An invite of a kind this app doesn't know offers no
                    // Accept (#511): it is hidden, not shown disabled.
                    if (answers.contains(InviteAnswer.accept))
                      BgeOnlineOnly(
                        enabled: !busy,
                        showNote: false,
                        child: FilledButton(
                          key: InviteInboxScreen.acceptKey(invite.id),
                          onPressed: busy || offline
                              ? null
                              : () => context.read<InviteInboxBloc>().add(
                                  InviteInboxAnswerRequested(
                                    InviteAnswer.accept,
                                    invite.id,
                                  ),
                                ),
                          child: Text(l10n.inviteInboxAccept),
                        ),
                      ),
                    BgeOnlineOnly(
                      enabled: !busy,
                      showNote: false,
                      child: TextButton(
                        key: InviteInboxScreen.declineKey(invite.id),
                        onPressed: busy || offline
                            ? null
                            : () => unawaited(_decline(context)),
                        child: Text(l10n.inviteInboxDecline),
                      ),
                    ),
                  ],
                ),
                // Only offline: online it would still take the Column's gap.
                if (offline) const BgeOnlineOnlyNote(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _OutcomeBanner extends StatelessWidget {
  const _OutcomeBanner({
    required this.outcome,
    required this.dismissFocus,
    required this.onDismiss,
    this.onOpenHousehold,
    this.onOpenEvent,
  });

  final InviteInboxOutcome outcome;
  final FocusNode dismissFocus;
  final VoidCallback onDismiss;
  final void Function(BuildContext context, String householdId)?
  onOpenHousehold;
  final void Function(BuildContext context, String eventId)? onOpenEvent;

  @override
  Widget build(BuildContext context) {
    final l10n = InvitesLocalizations.of(context);
    final name = _contextName(l10n, outcome.context);
    final accepted = outcome.accepted;
    final openHousehold = onOpenHousehold;
    final openEvent = onOpenEvent;

    final (tone, message) = switch (outcome.result) {
      InviteAnswerResult.done => (
        BgeBannerTone.success,
        switch (accepted) {
          JoinedHousehold() => l10n.inviteInboxJoined(name),
          JoinedEvent() => l10n.inviteInboxAttending(name),
          // A decline: an accept that was done always says what it joined.
          null => l10n.inviteInboxDeclined,
        },
      ),
      InviteAnswerResult.refused => (
        BgeBannerTone.warning,
        inviteAnswerMessage(
          l10n,
          outcome.action,
          outcome.error ?? outcome,
          context: outcome.context,
        ),
      ),
      InviteAnswerResult.failed => (
        BgeBannerTone.error,
        inviteAnswerMessage(
          l10n,
          outcome.action,
          outcome.error ?? outcome,
          context: outcome.context,
        ),
      ),
    };

    return BgeInlineBanner(
      key: InviteInboxScreen.outcomeKey,
      tone: tone,
      message: message,
      action: Wrap(
        // The banner puts its action at the end edge. Once the two buttons
        // no longer fit on one line, this keeps the second one there too.
        alignment: WrapAlignment.end,
        children: [
          if ((accepted, openHousehold) case (
            JoinedHousehold(:final householdId),
            final open?,
          ))
            TextButton(
              key: InviteInboxScreen.openHouseholdKey,
              onPressed: () => open(context, householdId),
              child: Text(l10n.inviteInboxOpenHousehold),
            ),
          if ((accepted, openEvent) case (
            JoinedEvent(:final eventId),
            final open?,
          ))
            TextButton(
              key: InviteInboxScreen.openEventKey,
              onPressed: () => open(context, eventId),
              child: Text(l10n.inviteInboxOpenEvent),
            ),
          TextButton(
            focusNode: dismissFocus,
            onPressed: onDismiss,
            child: Text(l10n.invitesDismiss),
          ),
        ],
      ),
    );
  }
}
