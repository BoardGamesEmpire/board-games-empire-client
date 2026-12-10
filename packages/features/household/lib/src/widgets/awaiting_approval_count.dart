import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:household/src/bloc/awaiting_approval_count_cubit.dart';
import 'package:household/src/bloc/household_member_actions_bloc.dart';
import 'package:household/src/bloc/household_member_actions_state.dart';
import 'package:household/src/permissions/household_actions.dart';
import 'package:network_interface/network_interface.dart';
import 'package:ui/ui.dart';

/// Reads how many of a household's invites await approval (#489), and builds
/// [builder] with the count: null until a read succeeds, and again after one
/// fails, as [AwaitingApprovalCountCubit] has it.
///
/// Shared by the two places that show the count: the invites entry on the
/// household settings screen, and the badge on the household screen's
/// settings button (#1272).
///
/// The count is read as this is first built, and again:
///
/// - whenever the screen holding it comes back into view, from the invites
///   or from any route above it, since approving there changes the count. So
///   it holds after a deep link too.
/// - after each member removal, where [afterMemberRemoval] says a
///   [HouseholdMemberActionsBloc] is provided above. Removing a member
///   revokes the invites they sent, those awaiting approval among them
///   (backend#747), and the dialogs that start a removal never cover the
///   screen. Only a request's end emits an outcome.
///
/// A new [householdId] starts a new count, as a reconcile moves a household
/// onto the server's id (#306): the count belongs to the household the
/// server knows by that id.
class AwaitingApprovalCount extends StatelessWidget {
  const AwaitingApprovalCount({
    required this.householdId,
    required this.invites,
    required this.builder,
    this.afterMemberRemoval = false,
    super.key,
  });

  final String householdId;
  final HouseholdInviteRemoteDataSource invites;

  /// Whether to read again after a member removal. True needs a
  /// [HouseholdMemberActionsBloc] above.
  final bool afterMemberRemoval;

  /// Builds what shows the count, which is null while it is not known.
  final Widget Function(BuildContext context, int? count) builder;

  @override
  Widget build(BuildContext context) {
    final count = BlocBuilder<AwaitingApprovalCountCubit, int?>(
      builder: (context, count) => ReadAgainWhenUncovered(
        onUncovered: () =>
            unawaited(context.read<AwaitingApprovalCountCubit>().load()),
        child: builder(context, count),
      ),
    );

    return BlocProvider<AwaitingApprovalCountCubit>(
      key: ValueKey<String>(householdId),
      create: (_) {
        final cubit = AwaitingApprovalCountCubit(
          householdId: householdId,
          remote: invites,
        );
        unawaited(cubit.load());
        return cubit;
      },
      child: !afterMemberRemoval
          ? count
          : BlocListener<
              HouseholdMemberActionsBloc,
              HouseholdMemberActionsState
            >(
              listenWhen: (_, current) =>
                  current.outcome?.action == HouseholdMemberAction.remove,
              listener: (context, _) =>
                  unawaited(context.read<AwaitingApprovalCountCubit>().load()),
              child: count,
            ),
    );
  }
}
