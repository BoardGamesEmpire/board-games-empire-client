/// The `/household` children declared before the id route: create (#270) and
/// Recently deleted (#461).
///
/// Each is a legal `:householdId`, so the route table declares them first.
/// A screen handed one as an id answers with its not-found page rather than
/// asking the repository about a household nobody can have: the belt to the
/// route table's braces.
const Set<String> reservedHouseholdIds = {'create', 'deleted'};
