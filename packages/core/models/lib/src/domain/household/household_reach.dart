import 'package:models/src/domain/common/reach.dart';

/// The rungs the household forms offer, for the household's own reach and for
/// its game pool reach.
///
/// The backend's `HOUSEHOLD_REACHES` allows only these two today. The models,
/// parser and cache handle every rung on [Reach.ladder]; only the forms offer
/// fewer. Widening this list is #1268.
const List<Reach> householdReachesOffered = [Reach.private, Reach.friends];
