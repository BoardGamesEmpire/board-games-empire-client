import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/l10n/household_localizations.dart';
import 'package:household/src/bloc/send_household_invite_bloc.dart';
import 'package:household/src/bloc/send_household_invite_event.dart';
import 'package:household/src/bloc/send_household_invite_state.dart';
import 'package:household/src/invites/invite_refusal_message.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:household/src/widgets/household_role_label.dart';
import 'package:interfaces/orchestration.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:observability/observability.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';
import 'package:user_search/user_search.dart';

/// The form for inviting someone to a household (#455): by email address,
/// or by picking someone who has an account through user search.
///
/// The roles offered depend on [viewerRole] and, for a member, on the
/// household's [memberInvitePolicy] (#569), through [offerableInviteRoles].
/// A member under `NeedsApproval` is told an owner or admin has to approve
/// the invite first. A viewer who may offer none sees why instead of the
/// form: a guest never invites, the policy lets no member invite, this
/// version of the app doesn't recognise the policy or the viewer's role, or
/// the cache can't say yet. Only that last one offers Try again, through
/// [onRefresh]: a read of the household can bring a policy or a role the
/// cache lacks, but not one the app doesn't know. Only a deep link, or a
/// change under an open form, reaches any of these: nothing offers the form
/// to them.
///
/// No copy promises that a sent invite will stand. The server checks its
/// sender again when it is approved or accepted
/// (BoardGamesEmpire/board-games-empire-backend#747).
///
/// Decoupled from DI like the other household screens: the caller resolves
/// [viewerRole], [memberInvitePolicy] and the per-server
/// [HouseholdInviteRemoteDataSource] and [UserRemoteDataSource], and leaves
/// the screen in [onSent] or, for a member, [onMemberSent].
///
/// The screen holds its send's bloc, not a `BlocProvider`, so a send the
/// user walks away from still ends (#464). Left while one is on its way,
/// the bloc is kept until it settles, a SnackBar over the page the user went
/// to says it was sent, or, since the form's banner went with it, that it
/// wasn't, and then the bloc closes, through `closeWhenSettled`. One that
/// settles while the route is still on its way out is said the same way.
/// That late outcome calls neither [onSent] nor [onMemberSent]: the user has
/// already gone somewhere. No outcome is said once [session] has ended,
/// whether the screen is gone or still leaving: it is no news to whoever
/// signs in next (#694). The bloc closes either way.
///
/// The search is the shared user search (#499). Its copy comes from
/// `UserSearchLocalizations`, so the caller registers that delegate beside
/// this package's.
class SendHouseholdInviteScreen extends StatelessWidget {
  const SendHouseholdInviteScreen({
    required this.householdId,
    required this.viewerRole,
    required this.memberInvitePolicy,
    required this.remote,
    required this.users,
    required this.session,
    required this.onSent,
    required this.onMemberSent,
    this.onRefresh,
    super.key,
  });

  static const Key modeKey = Key('send_household_invite.mode');
  static const Key emailKey = Key('send_household_invite.email');
  static const Key searchKey = Key('send_household_invite.search');
  static const Key nameKey = Key('send_household_invite.name');
  static const Key roleKey = Key('send_household_invite.role');
  static const Key messageKey = Key('send_household_invite.message');
  static const Key submitKey = Key('send_household_invite.submit');
  static const Key errorKey = Key('send_household_invite.error');
  static const Key approvalNoteKey = Key('send_household_invite.approval_note');
  static const Key notAllowedKey = Key('send_household_invite.not_allowed');
  static const Key refreshKey = Key('send_household_invite.refresh');

  /// Per-result key: `send_household_invite.result_<userId>`.
  static Key resultKey(String userId) =>
      Key('send_household_invite.result_$userId');

  final String householdId;

  /// The viewer's role in the household, or null when the cache could not
  /// say.
  final HouseholdRole? viewerRole;

  /// The household's cached member invite policy, or null when the cache
  /// hasn't read its settings yet.
  final MemberInvitePolicy? memberInvitePolicy;
  final HouseholdInviteRemoteDataSource remote;

  /// What person mode searches through for someone who has an account.
  final UserRemoteDataSource users;

  /// The user session this screen was opened in, from the same container as
  /// [remote]. A send that settles after the screen is gone is said only
  /// while it is live (#694).
  final SessionLease session;

  /// Called once an owner's or admin's invite is sent, with this screen's
  /// context. A confirmation SnackBar is already showing, above the route.
  /// Not called for a send that lands once the user has left (#464).
  ///
  /// The one the screen had when its send's bloc was made is the one
  /// called, as with [onMemberSent]: a later build's may come from the next
  /// session, whose lease that send was never made under (#928).
  final void Function(BuildContext context) onSent;

  /// Called in place of [onSent] once a member's invite is sent, or that of
  /// anyone else who isn't an owner or admin by the time it lands. They
  /// can't read the household's invites, so the caller takes them where
  /// their own sent invites show (#569). Not called for a send that lands
  /// once the user has left (#464).
  final void Function(BuildContext context) onMemberSent;

  /// Reads the household again after a send is refused with 403: the
  /// policy or the viewer's role may have changed on another device. Also
  /// what Try again runs when the cache can't say yet whether the viewer
  /// may invite. Null skips the read, and offers no Try again.
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final roles = offerableInviteRoles(viewerRole, memberInvitePolicy);

    final member = viewerRole == HouseholdRole.householdMember;

    // The blocs sit above the gate, so a send on its way when the viewer
    // loses the form still lands, and the form it comes back to is still
    // sending rather than a fresh one to send again. Its end is answered
    // there too.
    return _SendInviteBlocs(
      // A new household is a new form (#466).
      key: ValueKey<String>(householdId),
      screen: this,
      child: roles.isEmpty
          ? _notAllowed(context, l10n)
          : BgePage(
              title: Text(l10n.inviteSendTitle),
              width: BgePageWidth.pane,
              child: _SendForm(
                roles: roles,
                approvalNote:
                    member &&
                    memberInvitePolicy == MemberInvitePolicy.needsApproval,
              ),
            ),
    );
  }

  Widget _notAllowed(BuildContext context, HouseholdLocalizations l10n) {
    final reason = _notAllowedText(l10n, viewerRole, memberInvitePolicy);
    return BgePage(
      title: Text(l10n.inviteSendTitle),
      width: BgePageWidth.pane,
      centerVertically: true,
      child: reason == null
          ? _CantTellYet(onRefresh: onRefresh)
          : Text(
              key: notAllowedKey,
              reason,
              style: Theme.of(context).textTheme.bodyLarge,
              textAlign: TextAlign.center,
            ),
    );
  }
}

/// The send form's blocs, for one household (#466): its send's, held here
/// so it outlives the route (#464), and its search's, on a provider. What is
/// said of a send's end is said here.
class _SendInviteBlocs extends StatefulWidget {
  const _SendInviteBlocs({
    required this.screen,
    required this.child,
    super.key,
  });

  final SendHouseholdInviteScreen screen;
  final Widget child;

  @override
  State<_SendInviteBlocs> createState() => _SendInviteBlocsState();
}

class _SendInviteBlocsState extends State<_SendInviteBlocs> {
  /// Held here rather than by a `BlocProvider`, which would close it with
  /// the route: a send still on its way then would never say how it ended.
  /// See [dispose].
  late final SendHouseholdInviteBloc _bloc;

  /// The lease the screen had when the bloc was made, beside the remote it
  /// came from: [dispose] can't trust a later build's.
  late final SessionLease _session;

  /// The ways out the screen had with [_session] (#928).
  late final void Function(BuildContext context) _onSent;
  late final void Function(BuildContext context) _onMemberSent;

  /// The messenger above the route, which says a bar only while [_session] is
  /// live, and this screen's strings, captured while the screen is mounted: a
  /// send that settles after it is gone is said with them, and [dispose] can't
  /// look them up.
  late final SessionMessenger _messenger = SessionMessenger(
    sessionIsLive: () => _session.isLive,
    sessionEnded: () => _session.ended,
  );
  late HouseholdLocalizations _l10n;

  @override
  void initState() {
    super.initState();
    final screen = widget.screen;
    _session = screen.session;
    _onSent = screen.onSent;
    _onMemberSent = screen.onMemberSent;
    _bloc = SendHouseholdInviteBloc(
      householdId: screen.householdId,
      remote: screen.remote,
      onRefresh: screen.onRefresh,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger.attach(context);
    _l10n = HouseholdLocalizations.of(context);
  }

  @override
  void dispose() {
    // Left with a send on its way: it settles, is said while the session
    // lives, and the bloc closes then. Otherwise the screen has already
    // shown whatever there was, and the bloc closes now.
    unawaited(
      closeWhenSettled<SendHouseholdInviteState>(
        current: _bloc.state,
        states: _bloc.stream,
        underWay: (state) => state is SendHouseholdInviteSending,
        outcomeOf: _lateOutcome,
        say: _messenger.say,
        close: _bloc.close,
      ),
    );
    super.dispose();
  }

  /// What is said of a send that settled after the screen went, or while it
  /// was going (#464): a sent invite as the listener says it, and a failure,
  /// whose banner went with the form, by the banner's heading. The banner's
  /// reason is left out: away from the form, there is nothing there to fix.
  String? _lateOutcome(SendHouseholdInviteState state) => switch (state) {
    SendHouseholdInviteSent() => _sentMessage(_l10n, state),
    SendHouseholdInviteFailed() => _l10n.inviteSendFailedTitle,
    SendHouseholdInviteEditing() || SendHouseholdInviteSending() => null,
  };

  /// Answers a send that has just ended.
  void _onEnded(BuildContext context, SendHouseholdInviteState state) {
    // Popped or removed, and mounted only for its exit: the user has left,
    // so the outcome is said as it would be once the screen had gone, a
    // failure too, and neither way back is taken (#464). By [dispose] it has
    // settled, so `closeWhenSettled` says nothing more.
    if (ModalRoute.isActiveOf(context) == false) {
      _messenger.say(_lateOutcome(state));
      return;
    }
    // A failure stays: the form draws it as a banner.
    if (state case final SendHouseholdInviteSent sent) {
      _messenger.say(_sentMessage(_l10n, sent));
      final screen = widget.screen;
      // Only a viewer who may read the household's invites goes back to
      // them. Anyone else, including a member whose role changed under a
      // send on its way, goes where their own sent invites show.
      if (householdRoleActions(
        screen.viewerRole,
      ).contains(HouseholdAction.manageInvites)) {
        _onSent(context);
      } else {
        _onMemberSent(context);
      }
    }
  }

  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider<SendHouseholdInviteBloc>.value(value: _bloc),
      BlocProvider(create: (_) => UserSearchBloc(remote: widget.screen.users)),
    ],
    child: BlocListener<SendHouseholdInviteBloc, SendHouseholdInviteState>(
      listenWhen: (_, state) =>
          state is SendHouseholdInviteSent ||
          state is SendHouseholdInviteFailed,
      listener: _onEnded,
      child: widget.child,
    ),
  );
}

/// What the SnackBar says once an invite is sent: sent, or sent for an
/// owner's or admin's approval. Said by the listener as the screen goes, or
/// as a late outcome for a send that lands once the user has left (#464).
String _sentMessage(
  HouseholdLocalizations l10n,
  SendHouseholdInviteSent state,
) => state.invite.status == HouseholdInviteStatus.awaitingApproval
    ? l10n.inviteSendDoneAwaitingApproval
    : l10n.inviteSendDone;

/// Why [role] may not send under [policy], or null when the cache can't say
/// yet. Reached only when [offerableInviteRoles] offers nothing.
String? _notAllowedText(
  HouseholdLocalizations l10n,
  HouseholdRole? role,
  MemberInvitePolicy? policy,
) => switch ((role, policy)) {
  (HouseholdRole.householdGuest, _) => l10n.inviteSendNotAllowedGuest,
  (HouseholdRole.householdMember, MemberInvitePolicy.off) =>
    l10n.inviteSendNotAllowedOff,
  (HouseholdRole.householdMember, MemberInvitePolicy.unknown) =>
    l10n.inviteSendNotAllowedUnrecognisedPolicy,
  (HouseholdRole.unknown, _) => l10n.inviteSendNotAllowedUnrecognisedRole,
  // A member whose household's policy the cache hasn't read, or a viewer
  // the cache can't place.
  _ => null,
};

/// The cache can't say yet whether the viewer may invite, with Try again
/// to read the household. The screen's caller redraws it with what the
/// read brings back, so a pass that answers leaves this page for the form
/// or a reason; one that doesn't leaves it as it was, to try again.
///
/// Try again is worded as the household screens' refresh banner words its
/// retry (#300), but this is not a banner. It is the whole page, centred
/// like the reasons the viewer may not invite, which take its place once
/// the read answers. A banner is an outcome arriving on a page that has
/// other content, and its live region and reveal would have nothing to do
/// here.
class _CantTellYet extends StatefulWidget {
  const _CantTellYet({required this.onRefresh});

  final Future<void> Function()? onRefresh;

  @override
  State<_CantTellYet> createState() => _CantTellYetState();
}

class _CantTellYetState extends State<_CantTellYet> {
  final BgeLogger _logger = BgeLogger('bge.household.invites.send');

  /// A read the viewer asked for is running.
  bool _refreshing = false;

  Future<void> _retry(Future<void> Function() onRefresh) async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await onRefresh();
    } on Object catch (error, stackTrace) {
      // Unreachable by contract; caught because the cost of being wrong is
      // a "Refreshing…" the viewer cannot clear.
      _logger.warn(
        'Household refresh escaped its own error handling',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (mounted) setState(() => _refreshing = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final onRefresh = widget.onRefresh;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          key: SendHouseholdInviteScreen.notAllowedKey,
          l10n.inviteSendNotAllowedUnknown,
          style: Theme.of(context).textTheme.bodyLarge,
          textAlign: TextAlign.center,
        ),
        if (onRefresh != null) ...[
          const BgeGap.lg(),
          BgeSubmitButton(
            key: SendHouseholdInviteScreen.refreshKey,
            label: l10n.householdRefreshRetry,
            progressLabel: l10n.householdRefreshInProgress,
            icon: Icons.refresh,
            expand: false,
            submitting: _refreshing,
            onPressed: () => unawaited(_retry(onRefresh)),
          ),
        ],
      ],
    );
  }
}

enum _Mode { email, person }

class _SendForm extends StatefulWidget {
  const _SendForm({required this.roles, required this.approvalNote});

  /// What the viewer may offer, in picker order. Never empty.
  final List<HouseholdRole> roles;

  /// Whether to say, above the submit, that an owner or admin approves the
  /// invite before its invitee sees it.
  final bool approvalNote;

  @override
  State<_SendForm> createState() => _SendFormState();
}

class _SendFormState extends State<_SendForm> {
  late final FormGroup _form = FormGroup({
    'email': FormControl<String>(validators: [Validators.delegate(_email)]),
    // Not a field: the person picked from the search. Disabled in email
    // mode, where it is not asked for, so it never blocks that submit.
    'picked': FormControl<String>(
      validators: [Validators.required],
      disabled: true,
    ),
    'search': FormControl<String>(),
    'name': FormControl<String>(
      validators: [
        Validators.delegate(
          (c) => _maxTrimmed(c, HouseholdInviteDraft.maxNameLength),
        ),
      ],
    ),
    'role': FormControl<HouseholdRole>(value: _defaultRole(widget.roles)),
    'message': FormControl<String>(
      validators: [
        Validators.delegate(
          (c) => _maxTrimmed(c, HouseholdInviteDraft.maxMessageLength),
        ),
      ],
    ),
  });

  _Mode _mode = _Mode.email;
  UserSummary? _picked;
  StreamSubscription<Object?>? _searchSubscription;
  StreamSubscription<Object?>? _editSubscription;

  /// Required, and an address once trimmed: the draft trims it, so a value
  /// with spaces around it is valid here.
  static Map<String, dynamic>? _email(AbstractControl<dynamic> control) {
    final value = control.value;
    final trimmed = value is String ? value.trim() : '';
    if (trimmed.isEmpty) return {ValidationMessage.required: true};
    return EmailValidator.emailRegex.hasMatch(trimmed)
        ? null
        : {ValidationMessage.email: true};
  }

  /// The draft's length limits, counted after trimming as the draft does.
  static Map<String, dynamic>? _maxTrimmed(
    AbstractControl<dynamic> control,
    int max,
  ) {
    final value = control.value;
    final trimmed = value is String ? value.trim() : '';
    return trimmed.length > max ? {ValidationMessage.maxLength: true} : null;
  }

  /// Member where it may be offered, which is everywhere today.
  static HouseholdRole _defaultRole(List<HouseholdRole> roles) =>
      roles.contains(HouseholdRole.householdMember)
      ? HouseholdRole.householdMember
      : roles.first;

  @override
  void didUpdateWidget(_SendForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The viewer's role changed under the form. A role no longer theirs to
    // offer is not left picked, where the picker would have no item for it.
    final role = _form.control('role');
    if (!widget.roles.contains(role.value)) {
      role.value = _defaultRole(widget.roles);
    }
  }

  @override
  void initState() {
    super.initState();
    _searchSubscription = _form.control('search').valueChanges.listen((query) {
      if (!mounted) return;
      // A new search drops the last pick: it may not be among the results.
      if (_picked != null) _pick(null);
      context.read<UserSearchBloc>().add(
        UserSearchQueryChanged(query as String? ?? ''),
      );
    });
    // A failure describes the values it was sent with, so any change,
    // including a mode switch, retires it. The bloc drops the event unless a
    // failure is showing.
    _editSubscription = _form.valueChanges.listen((_) {
      if (mounted) {
        context.read<SendHouseholdInviteBloc>().add(
          const SendHouseholdInviteEdited(),
        );
      }
    });
  }

  @override
  void dispose() {
    unawaited(_searchSubscription?.cancel());
    unawaited(_editSubscription?.cancel());
    _form.dispose();
    super.dispose();
  }

  void _setMode(_Mode mode) {
    setState(() => _mode = mode);
    final email = _form.control('email');
    final picked = _form.control('picked');
    if (mode == _Mode.email) {
      email.markAsEnabled();
      picked.markAsDisabled();
    } else {
      email.markAsDisabled();
      picked.markAsEnabled();
    }
  }

  void _pick(UserSummary? user) {
    setState(() => _picked = user);
    _form.control('picked').value = user?.id;
  }

  void _submit(bool submitting) {
    // Sending is a direct write (#49). Returning before the validity check
    // keeps an offline press from marking the form touched.
    if (submitting || BgeConnectivityScope.offlineOf(context)) return;
    if (!_form.valid) {
      _form.rejectSubmit();
      setState(() {});
      return;
    }
    final draft = HouseholdInviteDraft(
      invitee: switch (_mode) {
        _Mode.email => InviteeEmail(_form.control('email').value as String),
        _Mode.person => InviteeUser(_picked!.id),
      },
      inviteeName: _form.control('name').value as String?,
      role: _form.control('role').value as HouseholdRole,
      message: _form.control('message').value as String?,
    );
    context.read<SendHouseholdInviteBloc>().add(
      SendHouseholdInviteSubmitted(draft),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = HouseholdLocalizations.of(context);
    final searchL10n = UserSearchLocalizations.of(context);

    return BlocBuilder<SendHouseholdInviteBloc, SendHouseholdInviteState>(
      builder: (context, state) {
        // Sent counts too: the form is about to close.
        final submitting =
            state is SendHouseholdInviteSending ||
            state is SendHouseholdInviteSent;
        final pickedControl = _form.control('picked');

        return ReactiveForm(
          formGroup: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              // The send disables it, and a focused segment keeps its place
              // (#741).
              BgeFocusPark(
                parkedLabel: l10n.inviteSendModeParked,
                child: SegmentedButton<_Mode>(
                  key: SendHouseholdInviteScreen.modeKey,
                  segments: [
                    ButtonSegment(
                      value: _Mode.email,
                      label: Text(l10n.inviteSendByEmail),
                      icon: const Icon(Icons.alternate_email),
                    ),
                    ButtonSegment(
                      value: _Mode.person,
                      label: Text(l10n.inviteSendByPerson),
                      icon: const Icon(Icons.person_search_outlined),
                    ),
                  ],
                  selected: {_mode},
                  onSelectionChanged: submitting
                      ? null
                      : (selected) => _setMode(selected.single),
                ),
              ),
              const BgeGap.lg(),
              if (_mode == _Mode.email)
                BgeTextField(
                  key: SendHouseholdInviteScreen.emailKey,
                  formControlName: 'email',
                  label: l10n.inviteSendEmailLabel,
                  keyboardType: TextInputType.emailAddress,
                  autofillHints: const [AutofillHints.email],
                  autocorrect: false,
                  enableSuggestions: false,
                  readOnly: submitting,
                  validationMessages: {
                    ValidationMessage.required: (_) =>
                        l10n.inviteSendEmailRequired,
                    ValidationMessage.email: (_) => l10n.inviteSendEmailInvalid,
                  },
                )
              else ...[
                BgeTextField(
                  key: SendHouseholdInviteScreen.searchKey,
                  formControlName: 'search',
                  label: searchL10n.userSearchLabel,
                  helper: searchL10n.userSearchHint,
                  autocorrect: false,
                  readOnly: submitting,
                ),
                const BgeGap.sm(),
                UserSearchResultList(
                  isPicked: (user) => user.id == _picked?.id,
                  // Null while sending: the pick is fixed.
                  onPick: submitting ? null : _pick,
                  resultKey: SendHouseholdInviteScreen.resultKey,
                ),
                // Not a field, so it has no field's error line: announced
                // the way BgeTextField announces one.
                if (pickedControl.invalid && pickedControl.touched)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      l10n.inviteSendPickRequired,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
              const BgeGap.md(),
              BgeTextField(
                key: SendHouseholdInviteScreen.nameKey,
                formControlName: 'name',
                label: l10n.inviteSendNameLabel,
                readOnly: submitting,
                validationMessages: {
                  ValidationMessage.maxLength: (_) =>
                      l10n.inviteSendNameTooLong,
                },
              ),
              const BgeGap.md(),
              BgeDropdownField<HouseholdRole>(
                key: SendHouseholdInviteScreen.roleKey,
                formControlName: 'role',
                readOnly: submitting,
                label: l10n.inviteSendRoleLabel,
                items: [
                  for (final role in widget.roles)
                    BgeDropdownItem(
                      value: role,
                      label: householdRoleLabel(l10n, role),
                    ),
                ],
              ),
              const BgeGap.md(),
              BgeTextField(
                key: SendHouseholdInviteScreen.messageKey,
                formControlName: 'message',
                label: l10n.inviteSendMessageLabel,
                readOnly: submitting,
                textInputAction: TextInputAction.newline,
                keyboardType: TextInputType.multiline,
                minLines: 2,
                maxLines: 5,
                validationMessages: {
                  ValidationMessage.maxLength: (_) =>
                      l10n.inviteSendMessageTooLong,
                },
              ),
              const BgeGap.lg(),
              if (widget.approvalNote) ...[
                // Part of the form, not an outcome: it neither announces
                // itself nor scrolls into view.
                BgeInlineBanner(
                  key: SendHouseholdInviteScreen.approvalNoteKey,
                  message: l10n.inviteSendNeedsApprovalNote,
                  announce: false,
                  reveal: false,
                ),
                const BgeGap.md(),
              ],
              BgeFormActions(
                failure: state is SendHouseholdInviteFailed
                    ? BgeFormFailure(
                        key: SendHouseholdInviteScreen.errorKey,
                        title: l10n.inviteSendFailedTitle,
                        message: inviteRefusalMessage(
                          l10n,
                          HouseholdInviteAction.send,
                          state.error,
                        ),
                      )
                    : null,
                action: BgeOnlineOnly(
                  enabled: !submitting,
                  child: BgeSubmitButton(
                    key: SendHouseholdInviteScreen.submitKey,
                    label: l10n.inviteSendSubmit,
                    progressLabel: l10n.inviteSendSending,
                    submitting: submitting,
                    onPressed: BgeConnectivityScope.offlineOf(context)
                        ? null
                        : () => _submit(submitting),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
