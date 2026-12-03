import 'package:auth/src/sign_in_methods/sign_in_method_rows.dart';
import 'package:auth/src/sign_in_methods/sign_in_methods_event.dart';
import 'package:auth/src/sign_in_methods/sign_in_methods_state.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:interfaces/repositories.dart';
import 'package:models/domain.dart' show OidcStrategy;
import 'package:observability/observability.dart';

/// The state behind the Sign-in methods screen (#582): the user's methods,
/// the providers still open to link, and how the last link or unlink ended.
///
/// ## The session
///
/// On web every tab shares one session cookie, and a sign-in in another tab
/// moves it to another user under this screen (#432). The repository sends
/// over the server's own Dio, which is not gated, so a request sent then
/// would act as that user: a link would attach the provider to their
/// account. So `confirmSession` is asked before each action goes out: the
/// list read, a link, an unlink. A no fails the action, with nothing sent. A
/// list that was read is asked about again before it is shown. The read after
/// an unlink is asked about both times too. A no to either leaves the unlink,
/// which has already gone out, a success. A throw is a no. A null
/// `confirmSession`, as on native, is always yes (#587).
class SignInMethodsBloc extends Bloc<SignInMethodsEvent, SignInMethodsState> {
  SignInMethodsBloc({
    required AuthRepository repository,
    required this._strategies,
    required this._passwordSignInOffered,
    required this._returnPath,
    this._confirmSession,
  }) : _repository = repository,
       super(
         SignInMethodsState(
           status: SignInMethodsStatus.loading,
           linkSupported: repository.providerLinkSupported,
         ),
       ) {
    // One read at a time: a second retry added before the screen rebuilds
    // would otherwise race the first, and could land after an unlink with
    // the list from before it.
    on<SignInMethodsRequested>(_onRequested, transformer: droppable());
    // One handler for both writes, so droppable gates them together: a link
    // and an unlink added before the screen rebuilds can't both go out.
    on<SignInMethodWriteRequested>(
      (event, emit) => switch (event) {
        SignInMethodLinkRequested() => _onLink(event, emit),
        SignInMethodUnlinkRequested() => _onUnlink(event, emit),
      },
      transformer: droppable(),
    );
    on<SignInMethodsOutcomeCleared>(
      (_, emit) => emit(state.copyWith(outcome: () => null)),
    );
  }

  final AuthRepository _repository;
  final List<OidcStrategy> _strategies;

  /// Whether the server's discovery offers email and password sign-in, so
  /// that a password counts as a way in.
  final bool _passwordSignInOffered;
  final String _returnPath;
  final Future<bool> Function()? _confirmSession;
  final BgeLogger _log = BgeLogger('bge.auth.sign_in_methods');

  List<SignInMethod> _methods = const [];
  bool _returnTaken = false;

  Future<void> _onRequested(
    SignInMethodsRequested event,
    Emitter<SignInMethodsState> emit,
  ) async {
    // Take-once on the repository: only the first request reads it, so a
    // retry never shows the same result twice.
    if (!_returnTaken) {
      _returnTaken = true;
      final taken = _repository.takeProviderLinkReturn();
      if (taken != null) {
        emit(state.copyWith(outcome: () => _outcomeOfReturn(taken)));
      }
    }
    emit(state.copyWith(status: SignInMethodsStatus.loading));
    final read = await _confirmedList(emit);
    if (emit.isDone) return;
    if (read == null) {
      emit(state.copyWith(status: SignInMethodsStatus.loadFailed));
      return;
    }
    // The answer is kept only if the session is still this user's, so a
    // refused one leaves no rows for a later emit to show.
    _methods = read;
    emit(_loaded(state));
  }

  /// The list, read and confirmed as this user's. Null where it was not, or
  /// where [emit] is done and nobody is left to show it to.
  Future<List<SignInMethod>?> _confirmedList(
    Emitter<SignInMethodsState> emit,
  ) async {
    if (!await _confirmed('Sign-in methods list not read')) return null;
    if (emit.isDone) return null;
    final List<SignInMethod> read;
    try {
      read = await _repository.listSignInMethods();
    } on Exception {
      // Any failure to read the list reads the same: retry. An Error is a
      // bug and escapes.
      return null;
    }
    if (emit.isDone) return null;
    return await _confirmed('Sign-in methods list not shown') ? read : null;
  }

  Future<void> _onLink(
    SignInMethodLinkRequested event,
    Emitter<SignInMethodsState> emit,
  ) async {
    final providerId = event.strategy.providerId;
    emit(
      state.copyWith(linkingProviderId: () => providerId, outcome: () => null),
    );
    if (!await _confirmed('Sign-in method link not sent')) {
      if (emit.isDone) return;
      emit(
        state.copyWith(
          linkingProviderId: () => null,
          outcome: () => SignInMethodLinkFailed(
            providerId,
            ProviderLinkFailureReason.generic,
          ),
        ),
      );
      return;
    }
    if (emit.isDone) return;
    try {
      await _repository.linkProvider(event.strategy, returnPath: _returnPath);
    } on AuthSupersededException {
      // The session changed while the link was starting. The screen is
      // rebuilt for the new session, so there is nothing to say.
      if (!emit.isDone) emit(state.copyWith(linkingProviderId: () => null));
      return;
    } on Exception catch (e) {
      if (emit.isDone) return;
      final (reason, retryAfter) = _reasonOf(e);
      emit(
        state.copyWith(
          linkingProviderId: () => null,
          outcome: () => SignInMethodLinkFailed(
            providerId,
            reason,
            retryAfter: retryAfter,
          ),
        ),
      );
      return;
    } on Object {
      // An Error (native's UnsupportedError, say) is a bug: let the line
      // stop being busy, then let it escape as AuthBloc does.
      if (!emit.isDone) emit(state.copyWith(linkingProviderId: () => null));
      rethrow;
    }
    // The page stayed, so the user stopped the link: no outcome.
    if (!emit.isDone) emit(state.copyWith(linkingProviderId: () => null));
  }

  Future<void> _onUnlink(
    SignInMethodUnlinkRequested event,
    Emitter<SignInMethodsState> emit,
  ) async {
    final row = event.row;
    emit(
      state.copyWith(unlinkingId: () => row.method.id, outcome: () => null),
    );
    if (!await _confirmed('Sign-in method unlink not sent')) {
      if (emit.isDone) return;
      emit(
        state.copyWith(
          unlinkingId: () => null,
          outcome: () =>
              const SignInMethodUnlinkFailed(ProviderLinkFailureReason.generic),
        ),
      );
      return;
    }
    if (emit.isDone) return;
    try {
      await _repository.unlinkSignInMethod(row.method.id);
    } on Exception catch (e) {
      if (emit.isDone) return;
      // The rows stay as they were. If the server removed the method and
      // only its answer was lost (a network failure), the list still shows
      // it until the screen loads again. The server refuses removing the
      // last way in, so a stale row can only lead to a refused Unlink. If it
      // comes up, reload after a network failure only: a reload after a
      // rate limit spends another request, and one that fails mustn't turn
      // this into a load failure.
      final (reason, retryAfter) = _reasonOf(e);
      emit(
        state.copyWith(
          unlinkingId: () => null,
          outcome: () =>
              SignInMethodUnlinkFailed(reason, retryAfter: retryAfter),
        ),
      );
      return;
    } on Object {
      if (!emit.isDone) emit(state.copyWith(unlinkingId: () => null));
      rethrow;
    }

    final read = await _confirmedList(emit);
    if (emit.isDone) return;
    // A read refused or failed, or an answer the session no longer stands
    // behind, is not shown. The unlink worked, so keep that: drop the row
    // here and keep the screen loaded rather than turn a success into a load
    // failure.
    _methods =
        read ??
        [
          for (final m in _methods)
            if (m.id != row.method.id) m,
        ];
    emit(
      _loaded(
        state,
      ).copyWith(
        unlinkingId: () => null,
        outcome: () => SignInMethodUnlinked(row.label),
      ),
    );
  }

  /// Whether the session is still this screen's user's: `confirmSession` said
  /// yes, or there is none to ask. A no, or a throw, is logged as [stopped],
  /// and is a no.
  Future<bool> _confirmed(String stopped) async {
    final confirm = _confirmSession;
    if (confirm == null) return true;

    final bool confirmed;
    try {
      confirmed = await confirm();
    } on Object catch (error, stackTrace) {
      // The guard behind it never throws, but a callback may.
      _log.warn(
        '$stopped: the session could not be checked',
        error: error,
        stackTrace: stackTrace,
      );
      return false;
    }
    if (!confirmed) {
      _log.info(
        "$stopped: the session could not be confirmed as this user's",
      );
    }
    return confirmed;
  }

  SignInMethodsState _loaded(SignInMethodsState from) {
    final described = describeSignInMethods(
      _methods,
      _strategies,
      passwordSignInOffered: _passwordSignInOffered,
    );
    return from.copyWith(
      status: SignInMethodsStatus.loaded,
      rows: described.rows,
      linkable: described.linkable,
    );
  }

  SignInMethodsOutcome _outcomeOfReturn(ProviderLinkReturn r) => switch (r) {
    ProviderLinkSucceeded(:final providerId) => SignInMethodLinked(providerId),
    ProviderLinkFailed(:final providerId, :final failure) =>
      SignInMethodLinkFailed(providerId, failure.reason),
  };

  /// Maps what the repository threw to a reason, by type, never by text.
  /// Anything it does not name is generic.
  (ProviderLinkFailureReason, Duration?) _reasonOf(Exception e) => switch (e) {
    AuthProviderLinkException(:final reason) => (reason, null),
    AuthRateLimitedException(:final retryAfter) => (
      ProviderLinkFailureReason.rateLimited,
      retryAfter,
    ),
    AuthNetworkException() => (ProviderLinkFailureReason.network, null),
    _ => (ProviderLinkFailureReason.generic, null),
  };
}
