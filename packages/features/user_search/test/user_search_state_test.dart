import 'package:flutter_test/flutter_test.dart';
import 'package:models/domain.dart';
import 'package:user_search/user_search.dart';

void main() {
  test('results built with no total count the users they hold', () {
    const ana = UserSummary(id: 'u_2', username: 'ana');
    expect(const UserSearchResults([ana]).matched, 1);
  });
}
