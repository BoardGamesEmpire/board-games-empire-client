import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

/// What the invite page needs from the event detail beneath it (#510,
/// #1119).
///
/// The detail works it out from what it shows as its button is pressed, and
/// only an open detail has it: the page reads no event of its own. It carries
/// no roster: an invite row doesn't say who it invites, so the page can't
/// tell who is invited already, and the server's 409 says so instead.
final class InviteToEventArgs extends Equatable {
  const InviteToEventArgs({required this.roles});

  /// The roles the viewer may offer, in the order the page lists them.
  /// Never empty.
  final List<EventRole> roles;

  @override
  List<Object?> get props => [roles];
}

/// Who to invite, with which role and note, as the invite page answers it
/// (#1119). The detail sends it.
final class EventInviteRequest extends Equatable {
  const EventInviteRequest({
    required this.userId,
    required this.name,
    required this.role,
    this.message,
  });

  /// The person picked from the search.
  final String userId;

  /// What the event's screen calls them when it says how the invite went:
  /// their name, or the words that stand in for one, written to fall
  /// mid-sentence.
  final String name;

  /// One of [InviteToEventArgs.roles].
  final EventRole role;

  /// The note to them, trimmed, or null for none.
  final String? message;

  @override
  List<Object?> get props => [userId, name, role, message];
}
