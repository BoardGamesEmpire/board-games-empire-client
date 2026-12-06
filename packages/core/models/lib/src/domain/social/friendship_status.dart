/// Where a friendship row stands, as the server names it.
enum FriendshipStatus {
  accepted('Accepted'),
  blocked('Blocked'),
  declined('Declined'),
  pending('Pending'),
  withdrawn('Withdrawn');

  const FriendshipStatus(this.wireName);

  /// The value the server sends and accepts for this status.
  final String wireName;

  /// The status the server calls [value], or null for a value this client
  /// does not know.
  static FriendshipStatus? fromWire(String value) {
    for (final status in values) {
      if (status.wireName == value) {
        return status;
      }
    }

    return null;
  }
}
