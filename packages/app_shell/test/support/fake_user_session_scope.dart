import 'package:interfaces/orchestration.dart';

/// A user scope that holds whoever the shell last activated.
class FakeUserSessionScope implements UserSessionScope {
  @override
  String? activeUserId;

  @override
  Future<void> activate(String userId) async => activeUserId = userId;

  @override
  Future<void> deactivate() async => activeUserId = null;
}
