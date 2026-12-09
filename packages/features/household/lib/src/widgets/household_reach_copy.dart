import 'package:household/l10n/household_localizations.dart';
import 'package:models/domain.dart';

/// A reach's name, and the line under it that says what it means.
typedef ReachWords = ({String label, String detail});

/// A household reach's name, and the line under it that says who that lets
/// see the household and who's in it (#123), or null for [Reach.unknown],
/// which isn't offered.
///
/// A switch, so a new value doesn't compile until it has its copy. Every
/// rung on [Reach.ladder] has copy, though the forms offer only
/// `householdReachesOffered` for now: a stored rung the forms don't offer is
/// still shown, so it can be kept. Widening the offer is #1268.
ReachWords? householdReachCopy(
  HouseholdLocalizations l10n,
  Reach reach,
) => switch (reach) {
  Reach.private => (
    label: l10n.householdReachPrivate,
    detail: l10n.householdReachPrivateDetail,
  ),
  Reach.friends => (
    label: l10n.householdReachFriends,
    detail: l10n.householdReachFriendsDetail,
  ),
  Reach.friendsOfFriends => (
    label: l10n.householdReachFriendsOfFriends,
    detail: l10n.householdReachFriendsOfFriendsDetail,
  ),
  Reach.extendedNetwork => (
    label: l10n.householdReachExtendedNetwork,
    detail: l10n.householdReachExtendedNetworkDetail,
  ),
  Reach.public => (
    label: l10n.householdReachPublic,
    detail: l10n.householdReachPublicDetail,
  ),
  Reach.unknown => null,
};

/// A game pool reach's name, and the line under it that says who that lets
/// open the household's game pool (#123), or null for [Reach.unknown].
///
/// As [householdReachCopy], with the game pool in place of the household.
ReachWords? gamePoolReachCopy(
  HouseholdLocalizations l10n,
  Reach reach,
) => switch (reach) {
  Reach.private => (
    label: l10n.gamePoolReachPrivate,
    detail: l10n.gamePoolReachPrivateDetail,
  ),
  Reach.friends => (
    label: l10n.gamePoolReachFriends,
    detail: l10n.gamePoolReachFriendsDetail,
  ),
  Reach.friendsOfFriends => (
    label: l10n.gamePoolReachFriendsOfFriends,
    detail: l10n.gamePoolReachFriendsOfFriendsDetail,
  ),
  Reach.extendedNetwork => (
    label: l10n.gamePoolReachExtendedNetwork,
    detail: l10n.gamePoolReachExtendedNetworkDetail,
  ),
  Reach.public => (
    label: l10n.gamePoolReachPublic,
    detail: l10n.gamePoolReachPublicDetail,
  ),
  Reach.unknown => null,
};
