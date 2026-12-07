import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:friends/l10n/friends_localizations.dart';
import 'package:friends/src/data/friend_action_result.dart';
import 'package:friends/src/data/friend_relation.dart';
import 'package:friends/src/data/friendship_store.dart';
import 'package:friends/src/find_people/find_people_cubit.dart';
import 'package:friends/src/find_people/find_people_state.dart';
import 'package:friends/src/widgets/friend_action_button.dart';
import 'package:friends/src/widgets/friend_outcome_banner.dart';
import 'package:friends/src/widgets/friend_outcome_focus.dart';
import 'package:friends/src/widgets/friends_read_banner.dart';
import 'package:friends/src/widgets/person_row.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';
import 'package:reactive_forms/reactive_forms.dart';
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';
import 'package:user_search/user_search.dart';

/// Finds people on the active server by name or username, and says where
/// the user stands with each (#1212): send a friend request, withdraw the
/// one sent, or accept theirs.
///
/// The search is the shared user search's, which shows the first 20 people
/// it matched, and says how many more there are. Where each person stands
/// comes from the session's [FriendshipStore], read again as the page opens.
/// Until that read has landed nobody's relation is known, so each row offers
/// Add friend, disabled, and says nothing of where they stand; one that
/// failed says so, with a retry.
///
/// Online-only: every action is a direct write, so each waits for a
/// connection (#49). How the latest went is said in the page's footer, as
/// for any action on a list of any length (STYLE_GUIDE §4).
///
/// Decoupled from DI like the other feature screens: the caller resolves the
/// store and the user search's remote. The search field's label and hint
/// are the user search's, so the caller registers `UserSearchLocalizations`
/// beside this package's.
class FindPeopleScreen extends StatelessWidget {
  const FindPeopleScreen({required this.store, required this.users, super.key});

  /// The search's text field.
  static const Key searchFieldKey = Key('find_people.search');

  /// The bar that shows while the search waits for the server.
  static const Key loadingKey = Key('find_people.loading');

  /// The banner that says the friendships couldn't be read, and its retry.
  static const Key friendsErrorKey = Key('find_people.friends_error');
  static const Key retryKey = Key('find_people.retry');

  /// The line under the results that says how many more people matched.
  static const Key moreMatchesKey = Key('find_people.more_matches');
  static const Key outcomeKey = Key('find_people.outcome');

  /// Per-row keys.
  ///
  /// [rowKey] is held by the wrapper [BgeKeyedSliverList] puts around each
  /// row, not by the row, so a finder by it reaches the whole row (#549).
  static Key rowKey(String userId) => Key('find_people.row_$userId');
  static Key actionKey(FriendVerb verb, String userId) =>
      Key('find_people.${verb.name}_$userId');

  final FriendshipStore store;

  /// The user search, on the server the store's session is on.
  final UserRemoteDataSource users;

  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    // Another session's store, or another server's search, is another page.
    key: ValueKey<(FriendshipStore, UserRemoteDataSource)>((store, users)),
    providers: [
      BlocProvider<FindPeopleCubit>(
        create: (_) => FindPeopleCubit(store: store),
      ),
      BlocProvider<UserSearchBloc>(
        create: (_) => UserSearchBloc(remote: users),
      ),
    ],
    child: const _FindPeopleView(),
  );
}

/// The search field's control. Nothing is submitted: the query typed so far,
/// in a group only because `BgeTextField` binds to one.
const _queryControl = 'query';

class _FindPeopleView extends StatefulWidget {
  const _FindPeopleView();

  @override
  State<_FindPeopleView> createState() => _FindPeopleViewState();
}

class _FindPeopleViewState extends State<_FindPeopleView>
    with FriendOutcomeFocus {
  @override
  String get focusLabel => 'FindPeopleScreen';

  final FormGroup _form = FormGroup({_queryControl: FormControl<String>()});
  StreamSubscription<Object?>? _queries;

  /// A read the user asked for, from the banner, is out.
  bool _retrying = false;

  @override
  void initState() {
    super.initState();
    _queries = _form.control(_queryControl).valueChanges.listen((query) {
      if (!mounted) return;
      context.read<UserSearchBloc>().add(
        UserSearchQueryChanged(query as String? ?? ''),
      );
    });
  }

  @override
  void dispose() {
    unawaited(_queries?.cancel());
    _form.dispose();
    super.dispose();
  }

  void _retry(FindPeopleCubit cubit) {
    if (_retrying) return;
    setState(() => _retrying = true);
    unawaited(
      cubit.retry().whenComplete(() {
        if (mounted) setState(() => _retrying = false);
      }),
    );
  }

  void _dismissOutcome(FindPeopleCubit cubit) {
    handDismissFocusOn(shows: () => cubit.state.outcome != null);
    cubit.outcomeDismissed();
  }

  @override
  Widget build(BuildContext context) =>
      BlocConsumer<FindPeopleCubit, FindPeopleState>(
        // Each action that answers brings a new outcome, whatever it says.
        listenWhen: (previous, current) =>
            current.outcome != null &&
            !identical(current.outcome, previous.outcome),
        listener: (_, _) => handRowFocusOn<PersonRow>(),
        builder: (context, friendships) =>
            BlocBuilder<UserSearchBloc, UserSearchState>(
              builder: (context, search) => _page(context, friendships, search),
            ),
      );

  Widget _page(
    BuildContext context,
    FindPeopleState friendships,
    UserSearchState search,
  ) {
    final l10n = FriendsLocalizations.of(context);
    final searchL10n = UserSearchLocalizations.of(context);
    final tokens = BgeTokens.of(context);
    final cubit = context.read<FindPeopleCubit>();
    final inset = tokens.spaceLg;
    final shown = search is UserSearchResults ? search.users.length : 0;

    return BgePage.slivers(
      title: Focus(
        focusNode: headingFocus,
        child: Text(l10n.friendsFindPeopleTitle),
      ),
      width: BgePageWidth.pane,
      semanticChildCount: shown == 0 ? null : shown,
      // The bottom inset ends the slivers instead. The page would put it
      // around the footer, which would then be a band with nothing in it.
      padding: EdgeInsets.fromLTRB(inset, inset, inset, 0),
      // Above the search: it answers the whole page, not a search. Passed on
      // every build, so it is still there to hand its retry's focus on as
      // it goes.
      header: FriendsReadBanner(
        bannerKey: FindPeopleScreen.friendsErrorKey,
        retryKey: FindPeopleScreen.retryKey,
        // Once the friendships have loaded, a read that fails leaves the
        // relations as they were, which may no longer be how things stand.
        message: friendships.ready
            ? l10n.friendsFindPeopleStale
            : l10n.friendsFindPeopleFriendsFailed,
        // A retry the user asked for keeps it, busy, until it answers, so
        // its button keeps focus through the read (#607). A read that lands
        // clears the failure, and the banner goes with it.
        shows:
            friendships.friendsLoadFailed ||
            friendships.staleAfterFailure ||
            (_retrying && friendships.snapshot.failed),
        retrying: _retrying,
        onRetry: () => _retry(cubit),
        heading: headingFocus,
      ),
      // On every build: the page builds a different tree with a footer than
      // without one, so a footer that came and went would lose the scroll
      // position and focus. It pads itself only while it says something.
      footer: switch (friendships.outcome) {
        // A new banner for each answer, so one that says what the last said
        // is still heard: a live region speaks as it appears or changes. The
        // Dismiss's node is the page's, so focus on it stays.
        final outcome? => KeyedSubtree(
          key: ObjectKey(outcome),
          child: Padding(
            padding: EdgeInsets.only(
              top: tokens.spaceSm,
              bottom: tokens.spaceLg,
            ),
            child: FriendOutcomeBanner(
              bannerKey: FindPeopleScreen.outcomeKey,
              verb: outcome.verb,
              person: outcome.person,
              result: outcome.result,
              me: friendships.me,
              dismissFocus: dismissFocus,
              onDismiss: () => _dismissOutcome(cubit),
            ),
          ),
        ),
        null => const SizedBox.shrink(),
      },
      slivers: [
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(bottom: tokens.spaceMd),
            child: ReactiveForm(
              formGroup: _form,
              child: BgeTextField(
                key: FindPeopleScreen.searchFieldKey,
                formControlName: _queryControl,
                label: searchL10n.userSearchLabel,
                helper: searchL10n.userSearchHint,
                textInputAction: TextInputAction.search,
                // Names and usernames are not prose.
                autocorrect: false,
                enableSuggestions: false,
              ),
            ),
          ),
        ),
        ..._results(context, friendships, search),
        const SliverToBoxAdapter(child: BgeGap.lg()),
      ],
    );
  }

  /// What the search found, drawn from its state: nothing while the query
  /// is too short to send, as the shared result list draws it.
  List<Widget> _results(
    BuildContext context,
    FindPeopleState friendships,
    UserSearchState search,
  ) {
    final l10n = FriendsLocalizations.of(context);
    final searchL10n = UserSearchLocalizations.of(context);
    final theme = Theme.of(context);

    return switch (search) {
      UserSearchIdle() => const [],
      UserSearchLoading() => [
        SliverToBoxAdapter(
          child: Semantics(
            key: FindPeopleScreen.loadingKey,
            liveRegion: true,
            label: searchL10n.userSearchLoading,
            child: const ExcludeSemantics(child: LinearProgressIndicator()),
          ),
        ),
      ],
      // Said as it arrives: it takes the place of what the last search found.
      UserSearchFailed() => [
        SliverToBoxAdapter(
          child: Semantics(
            liveRegion: true,
            child: Text(
              searchL10n.userSearchFailed,
              style: theme.textTheme.bodyMedium,
            ),
          ),
        ),
      ],
      UserSearchResults(:final users) when users.isEmpty => [
        BgeStateSliver(
          child: BgeEmptyState(title: searchL10n.userSearchEmpty),
        ),
      ],
      UserSearchResults(:final users, :final matched) => [
        BgeKeyedSliverList<UserSummary>(
          items: users,
          keyOf: (user) => FindPeopleScreen.rowKey(user.id),
          itemBuilder: (context, user) =>
              _PersonFound(person: user, friendships: friendships),
        ),
        // The first page only (#1212): typing more finds fewer.
        if (matched > users.length)
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.only(top: BgeTokens.of(context).spaceSm),
              child: Text(
                l10n.friendsFindPeopleMoreMatches(matched - users.length),
                key: FindPeopleScreen.moreMatchesKey,
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ),
      ],
    };
  }
}

/// One person the search found, with where the user stands with them and
/// the one action that leads on from there, if any.
///
/// Until the friendships have loaded, nobody's relation is known: the row
/// says nothing of it and offers Add friend, disabled, saying why. While its
/// action is out ([FindPeopleState.busy]), that action stays enabled and
/// ignores presses, keeping its focus, and the row shows its spinner
/// (STYLE_GUIDE §5, #607). Each action is keyed by what it does, so one that
/// takes another's place, as Withdraw takes Add friend's once a request
/// lands, doesn't inherit its focus (#741): the outcome's Dismiss gets it.
class _PersonFound extends StatelessWidget {
  const _PersonFound({required this.person, required this.friendships});

  final UserSummary person;
  final FindPeopleState friendships;

  @override
  Widget build(BuildContext context) {
    final l10n = FriendsLocalizations.of(context);
    final cubit = context.read<FindPeopleCubit>();
    final name = person.label;
    final ready = friendships.ready;
    // The row's one action is the one pressed: nothing else on it can be.
    final busy = friendships.busy.contains(person.id);

    Widget action(
      FriendVerb verb, {
      required String label,
      required String semanticsLabel,
      bool filled = false,
    }) => FriendActionButton(
      verb: verb,
      buttonKey: FindPeopleScreen.actionKey(verb, person.id),
      label: label,
      semanticsLabel: semanticsLabel,
      filled: filled,
      waiting: busy,
      enabled: ready,
      reason: ready ? null : l10n.friendsFindPeopleNotReady,
      onPressed: () => unawaited(cubit.act(verb, person)),
    );

    final (status, actions) = switch (ready
        ? friendships.relationTo(person.id)
        : null) {
      null || FriendRelation.none => (
        null,
        [
          action(
            FriendVerb.send,
            label: l10n.friendsFindPeopleAdd,
            semanticsLabel: l10n.friendsFindPeopleAddFor(name),
            filled: true,
          ),
        ],
      ),
      FriendRelation.requestSent => (
        l10n.friendsFindPeopleRequestSent,
        [
          // At once, as on the Friends screen: the request can be sent
          // again.
          action(
            FriendVerb.withdraw,
            label: l10n.friendsWithdraw,
            semanticsLabel: l10n.friendsWithdrawFor(name),
          ),
        ],
      ),
      FriendRelation.requestReceived => (
        l10n.friendsFindPeopleRequestReceived,
        [
          action(
            FriendVerb.accept,
            label: l10n.friendsAccept,
            semanticsLabel: l10n.friendsAcceptFor(name),
            filled: true,
          ),
        ],
      ),
      FriendRelation.friends => (l10n.friendsFindPeopleFriends, <Widget>[]),
      FriendRelation.unavailable => (
        l10n.friendsFindPeopleUnavailable,
        <Widget>[],
      ),
    };

    return PersonRow(
      person: person,
      status: status,
      actions: actions,
      busy: busy,
    );
  }
}
