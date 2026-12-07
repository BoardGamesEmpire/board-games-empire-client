import 'package:equatable/equatable.dart';
import 'package:models/domain.dart';

/// What a user search is showing (#455, #499).
sealed class UserSearchState extends Equatable {
  const UserSearchState();

  @override
  List<Object?> get props => [];
}

/// No search: the query is too short to send.
final class UserSearchIdle extends UserSearchState {
  const UserSearchIdle();
}

/// The server is being asked.
final class UserSearchLoading extends UserSearchState {
  const UserSearchLoading();
}

/// Who matched. May be empty.
final class UserSearchResults extends UserSearchState {
  const UserSearchResults(this.users, {this.total});

  /// The first page of matches: all of them, or the first few of many.
  final List<UserSummary> users;

  /// How many people the server says matched, which can be more than [users]
  /// holds (#1212). Null when whoever built this state didn't give one;
  /// [matched] then counts [users].
  final int? total;

  /// How many people matched, whether or not [users] holds them all.
  int get matched => total ?? users.length;

  @override
  List<Object?> get props => [users, total];
}

/// The search got no usable answer. Typing again tries again.
final class UserSearchFailed extends UserSearchState {
  const UserSearchFailed();
}
