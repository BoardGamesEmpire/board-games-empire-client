import 'package:freezed_annotation/freezed_annotation.dart';

import 'package:models/src/domain/social/friendship_status.dart';
import 'package:models/src/domain/user/user_summary.dart';

part 'friendship.freezed.dart';

/// One friendship row as the server holds it: a request from the requester to
/// the addressee, and where it stands (#1213).
///
/// Read from the server when a screen opens and never stored on the device.
@freezed
abstract class Friendship with _$Friendship {
  const factory Friendship({
    required String id,
    required UserSummary requester,
    required UserSummary addressee,
    required FriendshipStatus status,
    required DateTime createdAt,
    required DateTime updatedAt,
    String? message,
    DateTime? respondedAt,
  }) = _Friendship;
  const Friendship._();

  /// The participant who is not [userId].
  UserSummary otherThan(String userId) =>
      requester.id == userId ? addressee : requester;

  /// Whether [userId] is the addressee of a pending request.
  bool isIncomingFor(String userId) =>
      status == FriendshipStatus.pending && addressee.id == userId;

  /// Whether [userId] is the requester of a pending request.
  bool isSentBy(String userId) =>
      status == FriendshipStatus.pending && requester.id == userId;
}
