import 'dart:async';

import 'package:events/l10n/events_localizations.dart';
import 'package:events/src/detail/event_invite_request.dart';
import 'package:events/src/widgets/event_labels.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';
import 'package:user_search/user_search.dart';

/// The invite page (#510, #1119): finds someone with an account through the
/// shared user search, takes the role they'll have and an optional message,
/// and pops its route with all of it as an [EventInviteRequest]. Back pops
/// nothing.
///
/// The page sends nothing. The event's screen beneath it opened it with
/// [args], and sends the invite once it is back on top, checked against the
/// event as it shows it then; its banner says how it went. So Send invite is
/// a choice made, not a request in flight.
///
/// - One person at a time, as the server takes one per invite. A tap on a
///   result picks that person in place of any other, and a new search drops
///   the pick, which may not be among its results.
/// - Anyone found can be picked. Nothing the page has says who is on the
///   event or invited already, and the server's refusal says so instead.
/// - The roles are the ones in [args], each with a line on what it lets the
///   person do, as the household change-role dialog has them. Participant,
///   the server's default, is chosen to start.
/// - The message is optional, as the household invite's is. It is trimmed,
///   and counted the server's way ([serverStringLength]) against
///   [EventInviteDraft.maxMessageLength]. Longer, Send invite is refused on
///   the field, which says why and takes the focus.
/// - Send invite waits for a pick, and for a connection: the event's screen
///   sends it straight to the server (#49).
///
/// The search's label and hint are the shared search's, from
/// `UserSearchLocalizations`, so the caller registers that delegate beside
/// this package's.
class InviteToEventScreen extends StatefulWidget {
  const InviteToEventScreen({
    required this.users,
    required this.args,
    super.key,
  });

  /// Key on the search field.
  static const Key searchKey = Key('invite_to_event.search');

  /// Key on the message field.
  static const Key messageKey = Key('invite_to_event.message');

  /// Key on the Send invite button.
  static const Key sendKey = Key('invite_to_event.send');

  /// Key on [role]'s option.
  static Key roleKey(EventRole role) =>
      Key('invite_to_event.role_${role.name}');

  /// Key on the search result for the user with [userId].
  static Key resultKey(String userId) => Key('invite_to_event.result_$userId');

  /// The per-server user search the page finds people through.
  final UserRemoteDataSource users;

  /// The roles the viewer may offer.
  final InviteToEventArgs args;

  @override
  State<InviteToEventScreen> createState() => _InviteToEventScreenState();
}

/// The search field's control. Not part of anything sent: the query typed so
/// far, in a group only because `BgeTextField` binds to one.
const _searchControl = 'search';

/// The message field's control.
const _messageControl = 'message';

class _InviteToEventScreenState extends State<InviteToEventScreen> {
  late final UserSearchBloc _search = UserSearchBloc(remote: widget.users);
  final FormGroup _form = FormGroup({
    _searchControl: FormControl<String>(),
    _messageControl: FormControl<String>(
      validators: [Validators.delegate(_messageFits)],
    ),
  });
  StreamSubscription<Object?>? _queries;

  /// The person picked, whom Send invite answers with.
  UserSummary? _picked;

  /// The role the person will have.
  late EventRole _role = widget.args.roles.contains(EventRole.participant)
      ? EventRole.participant
      : widget.args.roles.first;

  /// At most the draft's limit once trimmed, as the draft trims it, counted
  /// the server's way, so the page refuses exactly what the draft would.
  static Map<String, dynamic>? _messageFits(AbstractControl<dynamic> control) {
    final value = control.value;
    final trimmed = value is String ? value.trim() : '';
    return serverStringLength(trimmed) > EventInviteDraft.maxMessageLength
        ? {ValidationMessage.maxLength: true}
        : null;
  }

  @override
  void initState() {
    super.initState();
    _queries = _form.control(_searchControl).valueChanges.listen((query) {
      if (!mounted) return;
      // A new search drops the pick, which may not be among its results.
      if (_picked != null) setState(() => _picked = null);
      _search.add(UserSearchQueryChanged(query as String? ?? ''));
    });
  }

  @override
  void dispose() {
    unawaited(_queries?.cancel());
    _form.dispose();
    unawaited(_search.close());
    super.dispose();
  }

  void _pick(UserSummary user) => setState(() => _picked = user);

  void _send() {
    final picked = _picked;
    // A press that lands as the connection drops.
    if (picked == null || BgeConnectivityScope.offlineOf(context)) return;
    if (!_form.valid) {
      _form.rejectSubmit();
      setState(() {});
      return;
    }
    final message = (_form.control(_messageControl).value as String?)?.trim();
    Navigator.of(context).pop(
      EventInviteRequest(
        userId: picked.id,
        // Mid-sentence in the banner that says how it went.
        name:
            personName(
              displayName: picked.displayName,
              username: picked.username,
            ) ??
            EventsLocalizations.of(context).eventsAttendeeSomeone,
        role: _role,
        message: message == null || message.isEmpty ? null : message,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = EventsLocalizations.of(context);
    final searchL10n = UserSearchLocalizations.of(context);
    final theme = Theme.of(context);
    final offline = BgeConnectivityScope.offlineOf(context);

    return BlocProvider.value(
      value: _search,
      child: BgePage(
        title: Text(l10n.eventsInviteTitle),
        child: ReactiveForm(
          formGroup: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              BgeTextField(
                key: InviteToEventScreen.searchKey,
                formControlName: _searchControl,
                label: searchL10n.userSearchLabel,
                helper: searchL10n.userSearchHint,
                // Names and usernames are not prose.
                autocorrect: false,
                enableSuggestions: false,
              ),
              const BgeGap.sm(),
              UserSearchResultList(
                isPicked: (user) => user.id == _picked?.id,
                onPick: _pick,
                resultKey: InviteToEventScreen.resultKey,
              ),
              const BgeGap.lg(),
              Semantics(
                header: true,
                child: Text(
                  l10n.eventsInviteRole,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              const BgeGap.xs(),
              RadioGroup<EventRole>(
                groupValue: _role,
                onChanged: (role) {
                  if (role != null) setState(() => _role = role);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final role in widget.args.roles)
                      if (eventRoleLabel(l10n, role) case final label?)
                        BgeRowFocusRing(
                          outsideSides: true,
                          builder: (context, tile) => RadioListTile<EventRole>(
                            key: InviteToEventScreen.roleKey(role),
                            focusNode: tile.focusNode,
                            onFocusChange: tile.onFocusChange,
                            value: role,
                            contentPadding: EdgeInsets.zero,
                            title: Text(label),
                            subtitle: switch (_roleDescription(l10n, role)) {
                              final description? => Text(description),
                              null => null,
                            },
                          ),
                        ),
                  ],
                ),
              ),
              const BgeGap.md(),
              BgeTextField(
                key: InviteToEventScreen.messageKey,
                formControlName: _messageControl,
                label: l10n.eventsInviteMessageLabel,
                textInputAction: TextInputAction.newline,
                keyboardType: TextInputType.multiline,
                minLines: 2,
                maxLines: 5,
                validationMessages: {
                  ValidationMessage.maxLength: (_) =>
                      l10n.eventsInviteMessageTooLong,
                },
              ),
              const BgeGap.lg(),
              BgeOnlineOnly(
                enabled: _picked != null,
                child: BgeSubmitButton(
                  key: InviteToEventScreen.sendKey,
                  label: l10n.eventsInviteSend,
                  onPressed: _picked == null || offline ? null : _send,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// What [role] lets the person invited do once they accept, under its
/// option.
///
/// An invite never offers the host, nor a role this app does not recognise,
/// so neither has one.
String? _roleDescription(EventsLocalizations l10n, EventRole role) =>
    switch (role) {
      EventRole.participant => l10n.eventsRoleDescriptionParticipant,
      EventRole.guest => l10n.eventsRoleDescriptionGuest,
      EventRole.spectator => l10n.eventsRoleDescriptionSpectator,
      EventRole.coHost => l10n.eventsRoleDescriptionCoHost,
      EventRole.organizer => l10n.eventsRoleDescriptionOrganizer,
      EventRole.moderator => l10n.eventsRoleDescriptionModerator,
      EventRole.host || EventRole.unknown => null,
    };
