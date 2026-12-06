import 'package:flutter/material.dart';
import 'package:invites/l10n/invites_localizations.dart';
import 'package:ui_tokens/ui_tokens.dart';

/// An invite row's spinner while an action runs (#487), announced in words.
class InviteBusyIndicator extends StatelessWidget {
  const InviteBusyIndicator({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: InvitesLocalizations.of(context).inviteBusy,
    liveRegion: true,
    child: ExcludeSemantics(
      child: SizedBox.square(
        dimension: BgeTokens.of(context).spaceLg,
        child: const CircularProgressIndicator(strokeWidth: 2),
      ),
    ),
  );
}
