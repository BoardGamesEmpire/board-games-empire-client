import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:network_interface/network_interface.dart';

/// The household client, scripted per test with mocktail (#461).
class MockHouseholdRemote extends Mock implements HouseholdRemoteDataSource {}

/// A member of a deleted household's roster, named [name].
HouseholdMember restorableMember(
  String householdId,
  String userId, {
  String? name,
}) => HouseholdMember(
  id: 'm_$userId',
  userId: userId,
  householdId: householdId,
  role: HouseholdRole.householdMember,
  displayName: name,
  createdAt: DateTime.utc(2026),
  updatedAt: DateTime.utc(2026),
);

/// A row of the restorable list: the household [id] called [name], with
/// [members] by name, restorable until [until]. Null [until] is no end date.
RestorableHousehold restorable(
  String id, {
  String? name,
  List<String> members = const ['Ada'],
  DateTime? until,
}) => RestorableHousehold(
  household: (
    household: Household(
      id: id,
      name: name ?? 'Household $id',
      createdAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
      deletedAt: DateTime.utc(2026, 10, 9),
    ),
    members: [
      for (final (i, member) in members.indexed)
        restorableMember(id, 'u_${id}_$i', name: member),
    ],
  ),
  restorableUntil: until,
);

/// One page of the restorable list holding [rows].
PaginatedResult<RestorableHousehold> restorablePage(
  List<RestorableHousehold> rows, {
  int page = 1,
  int limit = 25,
  bool hasMore = false,
}) => PaginatedResult(
  items: rows,
  meta: PaginationMeta(
    page: page,
    limit: limit,
    total: rows.length,
    totalPages: hasMore ? page + 1 : page,
    hasMore: hasMore,
  ),
);

/// A request nothing answered, as offline.
const HouseholdRemoteTransientException noAnswer =
    HouseholdRemoteTransientException('no answer');

/// A server error.
const HouseholdRemoteTransientException serverError =
    HouseholdRemoteTransientException('server error', statusCode: 503);
