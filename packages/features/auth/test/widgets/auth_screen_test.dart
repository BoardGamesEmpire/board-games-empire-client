import 'dart:async';

import 'package:auth/l10n/auth_localizations.dart';
import 'package:auth/src/bloc/auth_bloc.dart';
import 'package:auth/src/bloc/auth_bloc_state.dart';
import 'package:auth/src/bloc/auth_event.dart';
import 'package:auth/src/screens/auth_screen.dart';
import 'package:auth/src/widgets/login_form.dart';
import 'package:auth/src/widgets/oidc_strategy_button.dart';
import 'package:auth/src/widgets/register_form.dart';
import 'package:bge_test_support/domain.dart';
import 'package:bge_test_support/widgets.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:interfaces/repositories.dart';
import 'package:mocktail/mocktail.dart';
import 'package:models/domain.dart';
import 'package:models/dto.dart' show AuthResponse;
import 'package:ui/ui.dart';
import 'package:ui_tokens/ui_tokens.dart';

import '../support/auth_test_fixtures.dart';

// #37 i18n: AuthScreen resolves all copy from AuthLocalizations, so the
// harness must provide the delegates; assertions keep matching the
// English template values.
Widget _wrap(Widget child, MockAuthBloc bloc, {ThemeData? theme}) =>
    MaterialApp(
      theme: theme ?? BgeTheme.light(),
      localizationsDelegates: AuthLocalizations.localizationsDelegates,
      supportedLocales: AuthLocalizations.supportedLocales,
      home: BlocProvider<AuthBloc>.value(value: bloc, child: child),
    );

/// [child] over a real bloc, where what matters is what reaches the screen
/// and when. `create`, as the router provides it: the provider closes the
/// bloc when the tree goes, without the test awaiting a close that never
/// settles under the fake-async zone.
Widget _wrapReal(Widget child, AuthRepository repository) => MaterialApp(
  theme: BgeTheme.light(),
  localizationsDelegates: AuthLocalizations.localizationsDelegates,
  supportedLocales: AuthLocalizations.supportedLocales,
  home: BlocProvider<AuthBloc>(
    create: (_) => AuthBloc(authRepository: repository),
    child: child,
  ),
);

/// A repository for [_wrapReal] whose session ends in this tab only (#541).
MockAuthRepository _repository() {
  final repo = MockAuthRepository();
  when(repo.watchAuthState).thenAnswer((_) => const Stream.empty());
  when(() => repo.providerSignInAvailability)
      .thenReturn(const ProviderSignInAvailable());
  when(repo.endSessionHere).thenAnswer((_) async => SessionEndScope.here);
  return repo;
}

AuthScreen _screen(ServerIdentity identity) =>
    AuthScreen(identity: identity, serverDisplayName: 'Test BGE Server');

/// Sets the render surface to a small window. `MediaQueryData.size` is metadata
/// and constrains nothing, so the viewport the banner has to be revealed within
/// has to come from the view.
///
/// 400dp tall rather than the checklist's 480: at 200% text scale this screen
/// overflows a 480dp viewport by only ~8dp, so a regression test pinned there
/// would reproduce #209 by a margin that any copy or spacing change could
/// erase, and would then pass while testing nothing. Desktop and browser are
/// first-class targets, so a window this short is a real one.
void _useNarrowWindow(WidgetTester tester) {
  useViewSize(tester, const Size(320, 400));
}

/// The failure banner's top edge in the page scroll viewport's own space.
///
/// Geometry rather than `findsOneWidget`, which passes for a banner scrolled
/// clean out of the viewport — the bug in #209, and the reason no existing
/// assertion in this file could catch it.
double _bannerTop(WidgetTester tester) =>
    topInViewport(tester, find.byKey(AuthScreen.failureBannerKey));

void main() {
  late MockAuthBloc mockBloc;

  setUp(() {
    mockBloc = MockAuthBloc();
    when(() => mockBloc.state).thenReturn(const AuthInitial());
    when(() => mockBloc.stream).thenAnswer((_) => const Stream.empty());
    stubProviderSignInAvailability(mockBloc);
  });

  group('AuthScreen', () {
    group('strategy rendering', () {
      testWidgets('shows LoginForm when server has email/password', (
        tester,
      ) async {
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        expect(find.byType(LoginForm), findsOneWidget);
      });

      testWidgets('does not show LoginForm when no email strategy', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrap(
            _screen(testServerIdentity().copyWith(strategies: const [])),
            mockBloc,
          ),
        );

        expect(find.byType(LoginForm), findsNothing);
      });

      testWidgets('shows OIDC buttons when server has OIDC strategy', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrap(
            _screen(
              testIdentityWithOidc(),
            ),
            mockBloc,
          ),
        );

        expect(find.byType(OidcStrategyButton), findsOneWidget);
      });

      testWidgets('shows both forms and divider when both strategies present', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrap(
            _screen(
              testIdentityWithOidc(),
            ),
            mockBloc,
          ),
        );

        expect(find.byType(LoginForm), findsOneWidget);
        expect(find.byType(OidcStrategyButton), findsOneWidget);
        expect(find.text('or'), findsOneWidget);
      });

      testWidgets('shows no-strategies message when server has none', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrap(
            _screen(testServerIdentity().copyWith(strategies: const [])),
            mockBloc,
          ),
        );

        expect(
          find.textContaining('no authentication methods configured'),
          findsOneWidget,
        );
        expect(find.byType(BgeEmptyState), findsOneWidget);
      });

      testWidgets('announces the no-strategies message as a live region', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _wrap(
            _screen(testServerIdentity().copyWith(strategies: const [])),
            mockBloc,
          ),
        );

        final node = tester.getSemantics(
          find.textContaining('no authentication methods configured'),
        );
        expect(node.flagsCollection.isLiveRegion, isTrue);
        expect(node.label, contains('no authentication methods configured'));
        handle.dispose();
      });
    });

    group('header semantics', () {
      // The title is the one live region whose child is the page title.
      final title = find.descendant(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is Semantics && widget.properties.liveRegion == true,
        ),
        matching: find.byType(Text),
      );

      testWidgets('reads the server name once', (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        final node = tester.getSemantics(find.text('Test BGE Server'));
        expect(node.getSemanticsData().label, 'Server: Test BGE Server');
        handle.dispose();
      });

      testWidgets('marks the title as a heading in both modes', (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        var node = tester.getSemantics(title.first);
        expect(node.getSemanticsData().label, 'Sign In');
        expect(node.flagsCollection.isHeader, isTrue);
        expect(node.flagsCollection.isLiveRegion, isTrue);

        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pumpAndSettle();

        node = tester.getSemantics(title.first);
        expect(node.getSemanticsData().label, 'Create Account');
        expect(node.flagsCollection.isHeader, isTrue);
        handle.dispose();
      });
    });

    group('sign-in/register toggle', () {
      testWidgets('switches to RegisterForm when toggle tapped', (
        tester,
      ) async {
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        expect(find.byType(LoginForm), findsOneWidget);

        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pump();

        expect(find.byType(RegisterForm), findsOneWidget);
        expect(find.byType(LoginForm), findsNothing);
      });

      testWidgets('switches back to LoginForm from RegisterForm', (
        tester,
      ) async {
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pump();

        await tester.tap(find.text('Already have an account? Sign in'));
        await tester.pump();

        expect(find.byType(LoginForm), findsOneWidget);
      });

      testWidgets('hides register toggle when sign-up is disabled', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrap(
            _screen(
              testServerIdentity().copyWith(
                strategies: [
                  testEmailAndPasswordStrategy(signUpDisabled: true),
                ],
              ),
            ),
            mockBloc,
          ),
        );

        expect(find.text("Don't have an account? Register"), findsNothing);
      });

      /// Pumps the screen on the register form, with the bloc's states under
      /// the test's control. Returns the stream.
      Future<StreamController<AuthBlocState>> pumpOnRegister(
        WidgetTester tester,
      ) async {
        final states = StreamController<AuthBlocState>();
        addTearDown(states.close);
        whenListen(mockBloc, states.stream, initialState: const AuthInitial());
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();
        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pumpAndSettle();
        return states;
      }

      /// Goes back to sign-in, clearing the failure as the real bloc does.
      Future<void> switchToSignIn(
        WidgetTester tester,
        StreamController<AuthBlocState> states,
      ) async {
        // Below the fold once the failure banner is up.
        final toggle = find.text('Already have an account? Sign in');
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        states.add(const AuthUnauthenticated());
        await tester.pumpAndSettle();
        expect(find.byType(LoginForm), findsOneWidget, reason: 'sanity');
      }

      // Discovery said registration was open when the form was built, and
      // the server has closed it since. Offering the form again would only
      // get the same refusal (#443).
      testWidgets('a refused registration hides Create account once the user '
          'leaves the register form', (tester) async {
        final states = await pumpOnRegister(tester);

        states.add(const AuthFailureRegistrationDisabled());
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(RegisterForm),
            matching: find.text(
              'Registration is currently disabled on this server.',
            ),
          ),
          findsOneWidget,
        );

        await switchToSignIn(tester, states);

        expect(
          tester.widget<LoginForm>(find.byType(LoginForm)).onSwitchToRegister,
          isNull,
        );
        expect(find.text("Don't have an account? Register"), findsNothing);
      });

      testWidgets('a server that never refused registration still offers '
          'it', (tester) async {
        final states = await pumpOnRegister(tester);

        states.add(const AuthFailureEmailAlreadyExists());
        await tester.pumpAndSettle();
        await switchToSignIn(tester, states);

        expect(
          tester.widget<LoginForm>(find.byType(LoginForm)).onSwitchToRegister,
          isNotNull,
        );
      });
    });

    group('server display', () {
      testWidgets('shows server display name', (tester) async {
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        expect(find.textContaining('Test BGE Server'), findsOneWidget);
      });
    });

    group('Manage servers (#134)', () {
      final manageServers = find.widgetWithText(TextButton, 'Manage servers');

      Widget screenWith(
        ServerIdentity identity, {
        VoidCallback? onManageServers,
      }) => _wrap(
        AuthScreen(
          identity: identity,
          serverDisplayName: 'Test BGE Server',
          onManageServers: onManageServers,
        ),
        mockBloc,
      );

      testWidgets('Manage servers shows only when given a callback', (
        tester,
      ) async {
        await tester.pumpWidget(screenWith(testIdentityWithOidc()));
        expect(find.text('Manage servers'), findsNothing);

        await tester.pumpWidget(
          screenWith(testIdentityWithOidc(), onManageServers: () {}),
        );
        expect(manageServers, findsOneWidget);
        // Below the forms: after the last way in the server offers.
        expect(
          tester.getTopLeft(manageServers).dy,
          greaterThan(tester.getBottomLeft(find.byType(OidcStrategyButton)).dy),
        );

        // A server that offers no way in is where someone is most stuck.
        await tester.pumpWidget(
          screenWith(
            testServerIdentity().copyWith(strategies: const []),
            onManageServers: () {},
          ),
        );
        expect(manageServers, findsOneWidget);
      });

      testWidgets('tapping it calls back', (tester) async {
        var calls = 0;
        await tester.pumpWidget(
          screenWith(testServerIdentity(), onManageServers: () => calls++),
        );

        await tester.ensureVisible(manageServers);
        await tester.pumpAndSettle();
        await tester.tap(manageServers);
        await tester.pump();

        expect(calls, 1);
      });

      testWidgets('it stays available while a sign-in runs or has failed', (
        tester,
      ) async {
        for (final state in [
          const AuthLoading(),
          AuthLoading(providerId: kOidcStrategy.providerId),
          const AuthFailureInvalidCredentials(),
          const AuthFailureProviderSignIn(ProviderSignInFailureReason.generic),
        ]) {
          whenListen(
            mockBloc,
            const Stream<AuthBlocState>.empty(),
            initialState: state,
          );
          var calls = 0;
          await tester.pumpWidget(
            screenWith(testIdentityWithOidc(), onManageServers: () => calls++),
          );
          await tester.pump();

          await tester.ensureVisible(manageServers);
          await tester.pump();
          await tester.tap(manageServers);
          await tester.pump();

          expect(calls, 1, reason: '$state');
          // Unmounted between states, so each starts as it would on arrival.
          await tester.pumpWidget(const SizedBox.shrink());
        }
      });

      testWidgets('it can be reached at 320dp and 2.0 with the keyboard up', (
        tester,
      ) async {
        useViewSize(tester, const Size(320, 800));
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.resetViewInsets);
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        var calls = 0;
        await tester.pumpWidget(
          screenWith(testIdentityWithOidc(), onManageServers: () => calls++),
        );
        await tester.showKeyboard(find.byType(TextField).first);
        await tester.pumpAndSettle();

        await tester.ensureVisible(manageServers);
        await tester.pumpAndSettle();
        expect(
          tester.getRect(manageServers).bottom,
          lessThanOrEqualTo(800 - 300),
        );
        await tester.tap(manageServers);
        await tester.pump();

        expect(tester.takeException(), isNull);
        expect(calls, 1);
      });

      testWidgets('it comes after the provider buttons in the focus order', (
        tester,
      ) async {
        await tester.pumpWidget(
          screenWith(testIdentityWithOidc(), onManageServers: () {}),
        );
        await tester.pumpAndSettle();

        Focus.of(
          tester.element(
            find.descendant(
              of: find.byType(OidcStrategyButton),
              matching: find.byType(Text),
            ),
          ),
        ).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();

        expect(
          Focus.of(tester.element(find.text('Manage servers'))).hasPrimaryFocus,
          isTrue,
        );
      });
    });

    group('error handling', () {
      testWidgets('shows an inline banner on an operation failure kind', (
        tester,
      ) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureInvalidCredentials(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();

        // The screen maps the kind to the localized message.
        expect(find.text('Incorrect email or password.'), findsOneWidget);
        // In a banner, not a SnackBar: the screen stays put through a
        // failure, so the message belongs on it (#191). Asserting the
        // surface — the earlier version checked only that the copy existed,
        // which passed for any surface at all.
        expect(find.byKey(AuthScreen.failureBannerKey), findsOneWidget);
        expect(find.byType(SnackBar), findsNothing);
      });

      testWidgets('a reply this device could not decode does not blame the '
          'connection (#357)', (tester) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureLocalDecode(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();

        // The server answered; only this device failed to read the reply.
        expect(
          find.text(
            "This device could not read the server's reply. Please "
            'try again.',
          ),
          findsOneWidget,
        );
        expect(
          find.text('Could not reach the server. Check your connection.'),
          findsNothing,
        );
      });

      // The copy asserts neither that an account was created nor why: a
      // duplicate sign-up on a verification-required server gets the same
      // envelope as a new one (#331).
      testWidgets('a session the server did not grant says so, without '
          'calling it a server fault (#331)', (tester) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureSessionNotGranted(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();

        expect(
          find.text(
            "This server accepted your details but didn't sign you in. It "
            'may need you to confirm your email first — check your inbox, '
            'then sign in.',
          ),
          findsOneWidget,
        );
        expect(
          find.text('Something went wrong on the server. Please try again.'),
          findsNothing,
        );
      });

      // The server signed the user in and this device could not keep the
      // session (#726). The fault is the device's, so the copy blames
      // neither the server nor the password.
      testWidgets('a session this device could not store points at the '
          'device, not the server (#726)', (tester) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureDeviceStorage(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();

        expect(
          find.text(
            "Couldn't save your sign-in on this device. Make sure it has "
            'free storage space, then try again.',
          ),
          findsOneWidget,
        );
        expect(
          find.text('Something went wrong on the server. Please try again.'),
          findsNothing,
        );
      });

      // The password was right and the account has two-factor turned on,
      // which this app has no step for yet (#704; the step is #1121). The
      // copy blames neither the password nor the server.
      testWidgets('a sign-in that needs a verification code says so, without '
          'calling it a server fault (#704)', (tester) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureTwoFactorRequired(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(AuthScreen.failureBannerKey),
            matching: find.text(
              'This account needs a verification code to sign in, and this '
              "app can't ask for one yet.",
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.text('Something went wrong on the server. Please try again.'),
          findsNothing,
        );
        expect(find.text('Incorrect email or password.'), findsNothing);
      });

      // The server checked the password and wants the address confirmed
      // first, so "incorrect password" would send the user to reset a
      // password that works (#394).
      testWidgets('an unverified sign-in shows the confirm-your-email '
          'message', (tester) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureEmailNotVerified(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(AuthScreen.failureBannerKey),
            matching: find.text(
              'Confirm your email before signing in. Check your inbox for '
              'the link, then try again.',
            ),
          ),
          findsOneWidget,
        );
        expect(find.text('Incorrect email or password.'), findsNothing);
      });

      testWidgets('retires the failure when the user edits a field', (
        tester,
      ) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureInvalidCredentials(),
          ]),
          initialState: const AuthFailureInvalidCredentials(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();
        expect(find.byKey(AuthScreen.failureBannerKey), findsOneWidget);

        await tester.enterText(
          find.byType(TextField).first,
          'someone@example.com',
        );
        await tester.pumpAndSettle();

        // Correcting the credentials the banner complains about has to
        // retire it. The banner is bound to bloc state and does not fade the
        // way the SnackBar it replaced did, so without this the user reads a
        // complaint about the value they are in the middle of replacing.
        verify(() => mockBloc.add(const AuthFailureCleared())).called(1);
      });

      testWidgets('retires the failure when the user switches modes', (
        tester,
      ) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureInvalidCredentials(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();
        expect(find.byKey(AuthScreen.failureBannerKey), findsOneWidget);

        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pump();

        // The banner is bound to bloc state, so unlike the SnackBar it
        // replaced it does not fade. Without an explicit retirement the
        // sign-in complaint stays pinned above the *registration* form.
        verify(() => mockBloc.add(const AuthFailureCleared())).called(1);
      });
    });

    group('accessibility', () {
      testWidgets('server name has descriptive semantic label', (tester) async {
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        final handle = tester.ensureSemantics();

        expect(
          find.bySemanticsLabel(RegExp('Server:', caseSensitive: false)),
          findsOneWidget,
        );

        handle.dispose();
      });

      testWidgets('form title is visible to screen readers', (tester) async {
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        expect(find.text('Sign In'), findsWidgets);
      });

      testWidgets('title changes when switching to register mode', (
        tester,
      ) async {
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));

        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pump();

        expect(find.text('Create Account'), findsWidgets);
      });
    });

    group('rejected submit (#230)', () {
      testWidgets('a rejected sign-in brings its first error into view and '
          'focuses it, on a small window at 200% text scale', (tester) async {
        // Measured before `rejectSubmit`: at 320x400 the first error sat 5dp
        // above the viewport after a tap on "Sign In" with the form empty.
        _useNarrowWindow(tester);
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: _wrap(_screen(testServerIdentity()), mockBloc),
          ),
        );
        await tester.pumpAndSettle();
        FocusManager.instance.primaryFocus?.unfocus();
        final position = pageScrollOf(tester).position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(FilledButton, 'Sign In'));
        await tester.pumpAndSettle();

        final email = find.byType(EditableText).first;
        expect(tester.widget<EditableText>(email).focusNode.hasFocus, isTrue);
        final errorTop = topInViewport(
          tester,
          find.text('This field is required').first,
        );
        expect(errorTop, greaterThanOrEqualTo(0));
        expect(errorTop, lessThan(scrollViewportOf(tester).size.height));
      });

      testWidgets('a rejected register brings its first error into view and '
          'focuses it, on a small window at 200% text scale', (tester) async {
        // Measured before `rejectSubmit`: a user who scrolled down to reach
        // "Create Account" and tapped it with the form empty was left with the
        // first error 145dp above the viewport — a button that did nothing.
        useViewSize(tester, const Size(320, 480));
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: _wrap(_screen(testServerIdentity()), mockBloc),
          ),
        );
        await tester.pumpAndSettle();
        final toggle = find.text("Don't have an account? Register");
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        // Autofocus put the caret in the email field; a user who scrolled and
        // tapped the button has moved off it.
        FocusManager.instance.primaryFocus?.unfocus();
        final position = pageScrollOf(tester).position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();

        await tester.tap(find.widgetWithText(FilledButton, 'Create Account'));
        await tester.pumpAndSettle();

        final email = find.byType(EditableText).first;
        expect(tester.widget<EditableText>(email).focusNode.hasFocus, isTrue);
        final errorTop = topInViewport(
          tester,
          find.text('This field is required').first,
        );
        expect(errorTop, greaterThanOrEqualTo(0));
        expect(errorTop, lessThan(scrollViewportOf(tester).size.height));
      });
    });

    group('failure placement (#209, #211)', () {
      /// Pumps the screen at 320x400 and 200% text with the failure stream
      /// under the test's control, so a failure can land after the user has
      /// moved. Returns the stream.
      Future<StreamController<AuthBlocState>> pumpSmall(
        WidgetTester tester, {
        bool register = false,
      }) async {
        _useNarrowWindow(tester);
        final states = StreamController<AuthBlocState>();
        addTearDown(states.close);
        whenListen(mockBloc, states.stream, initialState: const AuthInitial());
        await tester.pumpWidget(
          MediaQuery(
            // Above MaterialApp on purpose: `MediaQuery.fromView` is inserted
            // by `View`, higher still, so this one wins for the subtree below.
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: _wrap(_screen(testServerIdentity()), mockBloc),
          ),
        );
        await tester.pumpAndSettle();
        if (register) {
          final toggle = find.text("Don't have an account? Register");
          await tester.ensureVisible(toggle);
          await tester.tap(toggle);
          await tester.pumpAndSettle();
        }
        return states;
      }

      testWidgets('a failure after the user scrolled to the submit lands on '
          'it, with the submit starting in view beneath', (tester) async {
        // #209's scenario. The banner used to sit at the top of the page, so
        // answering this tap scrolled the user away from the button they
        // pressed: measured, the submit's top edge ended at 474 in this 400dp
        // viewport, wholly below the window. Above the submit, it starts at
        // 386. Not wholly in view — at 200% text the titled banner and the
        // button together are taller than this window — but the answer and
        // the thing it answers are now read together.
        final states = await pumpSmall(tester);
        final position = pageScrollOf(tester).position;
        expect(
          position.maxScrollExtent,
          greaterThan(0),
          reason:
              'sanity: at 200% scale this screen must overflow the '
              'viewport, or there is nothing to scroll to',
        );
        position.jumpTo(position.maxScrollExtent);
        await tester.pumpAndSettle();

        states.add(const AuthFailureInvalidCredentials());
        await tester.pumpAndSettle();

        final banner = tester.getRect(find.byKey(AuthScreen.failureBannerKey));
        final submit = tester.getRect(find.byType(FilledButton).first);
        expect(
          _bannerTop(tester),
          moreOrLessEquals(BgeTokens.standard.spaceMd, epsilon: 0.5),
        );
        expect(submit.top - banner.bottom, BgeTokens.standard.spaceMd);
        expect(
          topInViewport(tester, find.byType(FilledButton).first),
          lessThan(scrollViewportOf(tester).size.height),
          reason: 'the button the failure answers starts in view',
        );
      });

      testWidgets('a failure submitted from the keyboard at the top of the '
          'page is revealed below it', (tester) async {
        // The other direction: the password field's "done" action submits
        // without the user ever scrolling to the button, so the banner above
        // the submit arrives below the viewport.
        final states = await pumpSmall(tester);
        expect(pageScrollOf(tester).position.pixels, 0, reason: 'sanity');

        states.add(const AuthFailureInvalidCredentials());
        await tester.pumpAndSettle();

        expect(
          _bannerTop(tester),
          moreOrLessEquals(BgeTokens.standard.spaceMd, epsilon: 0.5),
          reason:
              'the banner leads with its top edge, one spacing step below '
              'the viewport start so it is not flush against the window edge',
        );
      });
    });

    group('failure title (#211)', () {
      testWidgets('a sign-in failure is titled with the operation', (
        tester,
      ) async {
        whenListen(
          mockBloc,
          Stream.fromIterable([
            const AuthInitial(),
            const AuthFailureNetwork(),
          ]),
          initialState: const AuthInitial(),
        );

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();

        // "Could not reach the server" never says that signing in failed.
        final banner = find.byKey(AuthScreen.failureBannerKey);
        expect(
          find.descendant(of: banner, matching: find.text("Couldn't sign in")),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: banner,
            matching: find.text(
              'Could not reach the server. Check your connection.',
            ),
          ),
          findsOneWidget,
        );
      });

      Future<void> pumpRateLimited(
        WidgetTester tester,
        Duration? retryAfter, {
        bool register = false,
      }) async {
        final states = StreamController<AuthBlocState>();
        addTearDown(states.close);
        whenListen(mockBloc, states.stream, initialState: const AuthInitial());
        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();
        if (register) {
          await tester.tap(find.text("Don't have an account? Register"));
          await tester.pumpAndSettle();
        }
        states.add(AuthFailureRateLimited(retryAfter));
        await tester.pumpAndSettle();
      }

      testWidgets('a rate-limited sign-in shows "Too many attempts. Try again '
          'in 7 seconds." under "Couldn\'t sign in"', (tester) async {
        await pumpRateLimited(tester, const Duration(seconds: 7));

        final banner = find.byKey(AuthScreen.failureBannerKey);
        expect(
          find.descendant(of: banner, matching: find.text("Couldn't sign in")),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: banner,
            matching: find.text('Too many attempts. Try again in 7 seconds.'),
          ),
          findsOneWidget,
        );
      });

      testWidgets('a rate-limited registration is titled with its own '
          'operation', (tester) async {
        await pumpRateLimited(
          tester,
          const Duration(seconds: 1),
          register: true,
        );

        final banner = find.byKey(AuthScreen.failureBannerKey);
        expect(
          find.descendant(
            of: banner,
            matching: find.text("Couldn't finish signing up"),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: banner,
            matching: find.text('Too many attempts. Try again in 1 second.'),
          ),
          findsOneWidget,
        );
      });

      for (final wait in <Duration?>[null, Duration.zero]) {
        testWidgets('a rate-limited sign-in with a wait of $wait shows the '
            'no-number copy', (tester) async {
          await pumpRateLimited(tester, wait);

          expect(
            find.text('Too many attempts. Wait a moment, then try again.'),
            findsOneWidget,
          );
          expect(find.textContaining('0 seconds'), findsNothing);
        });
      }

      testWidgets('the rate-limit message is static text: no rebuild changes '
          'it over 3 s, and submit stays enabled', (tester) async {
        await pumpRateLimited(tester, const Duration(seconds: 7));

        const message = 'Too many attempts. Try again in 7 seconds.';
        expect(find.text(message), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        expect(find.text(message), findsOneWidget);
        expect(find.textContaining('6 seconds'), findsNothing);
        expect(
          tester
              .widget<FilledButton>(find.byType(FilledButton).first)
              .onPressed,
          isNotNull,
        );
      });

      testWidgets('a registration failure is titled with its own operation, '
          'in words true of every registration failure', (tester) async {
        final states = StreamController<AuthBlocState>();
        addTearDown(states.close);
        whenListen(mockBloc, states.stream, initialState: const AuthInitial());

        await tester.pumpWidget(_wrap(_screen(testServerIdentity()), mockBloc));
        await tester.pumpAndSettle();
        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pumpAndSettle();
        // The failure a title is easiest to get wrong for: the server
        // accepted the details and withheld only the session, so the account
        // may exist, and "Couldn't create account" would say it does not.
        states.add(const AuthFailureSessionNotGranted());
        await tester.pumpAndSettle();

        final banner = find.byKey(AuthScreen.failureBannerKey);
        expect(
          find.descendant(
            of: banner,
            matching: find.text("Couldn't finish signing up"),
          ),
          findsOneWidget,
        );
        expect(find.text("Couldn't sign in"), findsNothing);
      });
    });

    // The session ended in this tab because it couldn't start here, and may be
    // live in another (#541). It answers no submit, so it is titled as a
    // sign-in whichever form is up.
    group('a session that did not start (#541)', () {
      const copy =
          "Couldn't start your session in this tab. Reload the page or sign "
          'in again.';
      final banner = find.byKey(AuthScreen.failureBannerKey);
      final providerBanner = find.byKey(AuthScreen.providerFailureBannerKey);

      void expectTitledBanner() {
        expect(
          find.descendant(of: banner, matching: find.text("Couldn't sign in")),
          findsOneWidget,
        );
        expect(
          find.descendant(of: banner, matching: find.text(copy)),
          findsOneWidget,
        );
        expect(find.byType(BgeInlineBanner), findsOneWidget);
      }

      Future<StreamController<AuthBlocState>> pumpListening(
        WidgetTester tester, {
        ServerIdentity? identity,
      }) async {
        final states = StreamController<AuthBlocState>();
        addTearDown(states.close);
        whenListen(
          mockBloc,
          states.stream,
          initialState: const AuthUnauthenticated(),
        );
        await tester.pumpWidget(
          _wrap(_screen(identity ?? testServerIdentity()), mockBloc),
        );
        await tester.pumpAndSettle();
        return states;
      }

      testWidgets('says so on the sign-in form, in one live region', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        final states = await pumpListening(tester);

        states.add(const AuthFailureSessionNotStarted());
        await tester.pumpAndSettle();

        expectTitledBanner();
        expect(
          tester.getSemantics(find.text(copy)),
          isSemantics(
            label: "Couldn't sign in\n$copy",
            isLiveRegion: true,
            isFocusable: false,
          ),
        );
        handle.dispose();
      });

      testWidgets('is titled as a sign-in on the register form too', (
        tester,
      ) async {
        final states = await pumpListening(tester);
        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pumpAndSettle();

        states.add(const AuthFailureSessionNotStarted());
        await tester.pumpAndSettle();

        expect(find.byType(RegisterForm), findsOneWidget, reason: 'sanity');
        expectTitledBanner();
        expect(find.text("Couldn't finish signing up"), findsNothing);
      });

      testWidgets('shows one banner, on the form, where the server offers '
          'providers as well', (tester) async {
        final states = await pumpListening(
          tester,
          identity: testIdentityWithOidc(),
        );

        states.add(const AuthFailureSessionNotStarted());
        await tester.pumpAndSettle();

        expectTitledBanner();
        expect(providerBanner, findsNothing);
      });

      testWidgets('shows below an unsent-changes notice, which stays when a '
          'sign-in retires it', (tester) async {
        final repo = _repository();
        final signIn = Completer<AuthResponse>();
        when(
          () => repo.signIn(
            email: any(named: 'email'),
            password: any(named: 'password'),
          ),
        ).thenAnswer((_) => signIn.future);
        await tester.pumpWidget(
          _wrapReal(
            AuthScreen(
              identity: testServerIdentity(),
              serverDisplayName: 'Test BGE Server',
              unsentChangesCount: () async => 2,
            ),
            repo,
          ),
        );
        await tester.pumpAndSettle();
        // Filled first: an edit would retire the failure by itself.
        await tester.enterText(
          find.byType(TextField).at(0),
          'someone@example.com',
        );
        await tester.enterText(find.byType(TextField).at(1), 'password');
        tester
            .element(find.byType(LoginForm))
            .read<AuthBloc>()
            .add(const AuthSessionStartFailed());
        await tester.pumpAndSettle();

        final notice = find.byKey(AuthScreen.unsentChangesNoticeKey);
        expect(
          tester.getBottomLeft(notice).dy,
          lessThan(tester.getTopLeft(banner).dy),
        );

        final submit = find.widgetWithText(FilledButton, 'Sign In');
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pump();
        await tester.pump();

        expect(banner, findsNothing);
        expect(notice, findsOneWidget);
      });

      testWidgets('retires when the user edits a field', (tester) async {
        final repo = _repository();
        await tester.pumpWidget(
          _wrapReal(_screen(testServerIdentity()), repo),
        );
        tester
            .element(find.byType(LoginForm))
            .read<AuthBloc>()
            .add(const AuthSessionStartFailed());
        await tester.pumpAndSettle();
        expect(banner, findsOneWidget);

        await tester.enterText(find.byType(TextField).at(0), 's');
        await tester.pumpAndSettle();

        expect(banner, findsNothing);
      });
    });

    group('failure across a mode switch (#211)', () {
      testWidgets('a sign-in failure never renders in the registration form, '
          'not even for a frame', (tester) async {
        // The banner lives in each form now, so a switch unmounts one and
        // mounts the other. A failure still in the bloc when the registration
        // form first builds would render there under "Couldn't finish
        // signing up", and announce itself as new. A real bloc, because the
        // mock only records that the clear was dispatched — what matters is
        // that it lands before the next frame.
        final repo = _repository();
        when(
          () => repo.signIn(
            email: any(named: 'email'),
            password: any(named: 'password'),
          ),
        ).thenThrow(const AuthInvalidCredentialsException());
        await tester.pumpWidget(
          _wrapReal(_screen(testServerIdentity()), repo),
        );
        await tester.enterText(
          find.byType(TextField).at(0),
          'someone@example.com',
        );
        await tester.enterText(find.byType(TextField).at(1), 'wrong');
        await tester.tap(find.widgetWithText(FilledButton, 'Sign In'));
        await tester.pumpAndSettle();
        expect(find.byKey(AuthScreen.failureBannerKey), findsOneWidget);

        await tester.tap(find.text("Don't have an account? Register"));
        await tester.pump();

        expect(find.byType(RegisterForm), findsOneWidget, reason: 'sanity');
        expect(find.byKey(AuthScreen.failureBannerKey), findsNothing);
      });
    });

    // #142: a session the user didn't end can leave changes queued on the
    // device. The sign-in screen says how many, never whose.
    group('unsent changes notice', () {
      const splashKey = Key('splash');

      AuthScreen screenWithCount(Future<int> Function()? count) => AuthScreen(
        identity: testServerIdentity(),
        serverDisplayName: 'Test BGE Server',
        unsentChangesCount: count,
        splash: const SizedBox(key: splashKey),
      );

      // A cold read opens the server database first. Painted before it
      // lands, the fields would jump down under a finger when the notice
      // arrived.
      testWidgets('holds the splash until the count is in, then shows the '
          'notice and the fields together', (tester) async {
        final count = Completer<int>();
        await tester.pumpWidget(
          _wrap(screenWithCount(() => count.future), mockBloc),
        );
        await tester.pump();

        expect(find.byKey(splashKey), findsOneWidget);
        expect(find.byType(LoginForm), findsNothing);

        count.complete(2);
        await tester.pumpAndSettle();

        expect(find.byKey(splashKey), findsNothing);
        expect(find.byType(LoginForm), findsOneWidget);
        expect(find.byKey(AuthScreen.unsentChangesNoticeKey), findsOneWidget);
      });

      testWidgets('holds nothing where the count is unavailable', (
        tester,
      ) async {
        await tester.pumpWidget(_wrap(screenWithCount(null), mockBloc));

        expect(find.byKey(splashKey), findsNothing);
        expect(find.byType(LoginForm), findsOneWidget);
      });

      testWidgets('says how many changes are waiting, above the sign-in '
          'fields', (tester) async {
        await tester.pumpWidget(
          _wrap(screenWithCount(() async => 3), mockBloc),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            "3 changes haven't reached the server yet. Sign in with the "
            'same account to send them.',
          ),
          findsOneWidget,
        );
        expect(
          tester.getTopLeft(find.byKey(AuthScreen.unsentChangesNoticeKey)).dy,
          lessThan(tester.getTopLeft(find.byType(LoginForm)).dy),
        );
      });

      testWidgets('announces itself as one live region, and nothing in it '
          'takes focus', (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(
          _wrap(screenWithCount(() async => 2), mockBloc),
        );
        await tester.pumpAndSettle();

        // Through the message text, as the banner's own suite does: the merge
        // boundary sits below the banner's root.
        const message =
            "2 changes haven't reached the server yet. Sign in with the same "
            'account to send them.';
        expect(
          tester.getSemantics(find.text(message)),
          isSemantics(label: message, isLiveRegion: true, isFocusable: false),
        );
        handle.dispose();
      });

      testWidgets('uses the singular for one change', (tester) async {
        await tester.pumpWidget(
          _wrap(screenWithCount(() async => 1), mockBloc),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            "1 change hasn't reached the server yet. Sign in with the same "
            'account to send it.',
          ),
          findsOneWidget,
        );
      });

      testWidgets('shows nothing when no changes are waiting', (tester) async {
        await tester.pumpWidget(
          _wrap(screenWithCount(() async => 0), mockBloc),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(AuthScreen.unsentChangesNoticeKey), findsNothing);
      });

      testWidgets('shows nothing where the count is unavailable — web, or a '
          'composition without it', (tester) async {
        await tester.pumpWidget(_wrap(screenWithCount(null), mockBloc));
        await tester.pumpAndSettle();

        expect(find.byKey(AuthScreen.unsentChangesNoticeKey), findsNothing);
      });

      testWidgets('reads the count once when the screen appears, not on every '
          'rebuild', (tester) async {
        var reads = 0;
        whenListen(
          mockBloc,
          Stream<AuthBlocState>.fromIterable(const [
            AuthLoading(),
            AuthFailureInvalidCredentials(),
            AuthUnauthenticated(),
          ]),
          initialState: const AuthUnauthenticated(),
        );
        await tester.pumpWidget(
          _wrap(
            screenWithCount(() async {
              reads++;
              return 2;
            }),
            mockBloc,
          ),
        );
        await tester.pumpAndSettle();

        expect(reads, 1);
        expect(find.byKey(AuthScreen.unsentChangesNoticeKey), findsOneWidget);
      });

      // The gate swaps this screen for its splash while a session is live.
      // A session that starts and ends before the next frame never shows
      // that splash, so the screen stays up through it: the shell's
      // recovery from an activation that fails at once.
      testWidgets('reads the count again when a session ends while the '
          'screen is still up', (tester) async {
        final states = StreamController<AuthBlocState>();
        addTearDown(states.close);
        whenListen(
          mockBloc,
          states.stream,
          initialState: const AuthUnauthenticated(),
        );
        final counts = [0, 2];
        var reads = 0;
        await tester.pumpWidget(
          _wrap(screenWithCount(() async => counts[reads++]), mockBloc),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(AuthScreen.unsentChangesNoticeKey), findsNothing);

        states
          ..add(const AuthLoading())
          ..add(AuthAuthenticated(session: testAuthResponse()))
          ..add(const AuthLoading())
          ..add(const AuthUnauthenticated());
        await tester.pumpAndSettle();

        expect(reads, 2);
        expect(find.byKey(AuthScreen.unsentChangesNoticeKey), findsOneWidget);
      });
    });

    group('accessibility audit', () {
      /// Both strategies, so the form, the divider and a provider button are
      /// all on the page.
      final both = testIdentityWithOidc();

      /// The screen for [identity], with the bloc parked in [state].
      Widget Function(ThemeData) screenIn(
        AuthBlocState state, {
        ServerIdentity? identity,
        Future<int> Function()? unsentChangesCount,
        VoidCallback? onManageServers,
      }) => (theme) {
        whenListen(
          mockBloc,
          const Stream<AuthBlocState>.empty(),
          initialState: state,
        );
        return _wrap(
          AuthScreen(
            identity: identity ?? both,
            serverDisplayName: 'Test BGE Server',
            unsentChangesCount: unsentChangesCount,
            onManageServers: onManageServers,
          ),
          mockBloc,
          theme: theme,
        );
      };

      Future<void> tapText(WidgetTester tester, Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> toRegister(WidgetTester tester) =>
          tapText(tester, find.text("Don't have an account? Register"));

      Future<void> rejectSignIn(WidgetTester tester) =>
          tapText(tester, find.widgetWithText(FilledButton, 'Sign In'));

      Future<void> rejectRegister(WidgetTester tester) async {
        await toRegister(tester);
        await tapText(
          tester,
          find.widgetWithText(FilledButton, 'Create Account'),
        );
      }

      /// Scrolls the page to its end, for what a state leaves below the fold
      /// at 320dp × 2.0, which the audit can't see from the top.
      Future<void> scrollToEnd(WidgetTester tester) async {
        final position = pageScrollOf(tester).position;
        position.jumpTo(position.maxScrollExtent);
      }

      /// [arrange], then [scrollToEnd].
      Future<void> Function(WidgetTester) thenScrollToEnd(
        Future<void> Function(WidgetTester) arrange,
      ) => (tester) async {
        await arrange(tester);
        await scrollToEnd(tester);
      };

      /// Settled first: the email field's autofocus brings its caret into
      /// view, which pulls a page scrolled before it back up.
      final settleThenScrollToEnd = thenScrollToEnd(
        (tester) => tester.pumpAndSettle(),
      );

      /// At rest: sign-in, which the register states switch away from.
      final initial = screenIn(const AuthInitial());

      auditScreen('sign-in', build: initial);

      auditScreen(
        'sign-in, scrolled to the end',
        build: initial,
        arrange: settleThenScrollToEnd,
      );

      auditScreen(
        'sign-in, rejected submit',
        build: initial,
        arrange: rejectSignIn,
      );

      auditScreen(
        'sign-in, rejected submit, scrolled to the end',
        build: initial,
        arrange: thenScrollToEnd(rejectSignIn),
      );

      auditScreen('register', build: initial, arrange: toRegister);

      auditScreen(
        'register, scrolled to the end',
        build: initial,
        arrange: thenScrollToEnd(toRegister),
      );

      auditScreen(
        'register, rejected submit',
        build: initial,
        arrange: rejectRegister,
      );

      auditScreen(
        'register, rejected submit, scrolled to the end',
        build: initial,
        arrange: thenScrollToEnd(rejectRegister),
      );

      final signInFailure = screenIn(const AuthFailureInvalidCredentials());

      auditScreen('sign-in failure', build: signInFailure);

      auditScreen(
        'sign-in failure, scrolled to the end',
        build: signInFailure,
        arrange: settleThenScrollToEnd,
      );

      auditScreen(
        'session that did not start',
        build: screenIn(
          const AuthFailureSessionNotStarted(),
          unsentChangesCount: () async => 2,
        ),
      );

      auditScreen(
        'session that did not start, providers only',
        build: screenIn(
          const AuthFailureSessionNotStarted(),
          identity: testServerIdentity().copyWith(
            strategies: const [kOidcStrategy],
          ),
        ),
      );

      // The banner reveals itself, which leaves the page at its end, so
      // there is no scrolled call.
      auditScreen(
        'provider sign-in failure',
        build: screenIn(
          const AuthFailureProviderSignIn(ProviderSignInFailureReason.generic),
        ),
      );

      // The submit's spinner never settles.
      final signingIn = screenIn(const AuthLoading());

      auditScreen('signing in', settle: false, build: signingIn);

      auditScreen(
        'signing in, scrolled to the end',
        settle: false,
        build: signingIn,
        arrange: scrollToEnd,
      );

      // Nor does the provider button's.
      final providerOpen = screenIn(
        AuthLoading(providerId: kOidcStrategy.providerId),
      );

      auditScreen('provider sign-in open', settle: false, build: providerOpen);

      auditScreen(
        'provider sign-in open, scrolled to the end',
        settle: false,
        build: providerOpen,
        arrange: scrollToEnd,
      );

      Widget addressMismatch(ThemeData theme) {
        stubProviderSignInAvailability(
          mockBloc,
          const ProviderSignInAddressMismatch('https://auth.example.com'),
        );
        return initial(theme);
      }

      auditScreen(
        'provider sign-in unavailable (address mismatch)',
        build: addressMismatch,
      );

      auditScreen(
        'provider sign-in unavailable (address mismatch), scrolled to the end',
        build: addressMismatch,
        arrange: settleThenScrollToEnd,
      );

      final unsentChanges = screenIn(
        const AuthInitial(),
        unsentChangesCount: () async => 3,
      );

      auditScreen('unsent changes', build: unsentChanges);

      auditScreen(
        'unsent changes, scrolled to the end',
        build: unsentChanges,
        // Also because the page is built only once the count is in.
        arrange: settleThenScrollToEnd,
      );

      final noStrategies = screenIn(
        const AuthInitial(),
        identity: testServerIdentity().copyWith(strategies: const []),
      );

      // #134: last on the page, so the end is where it shows.
      final withManageServers = screenIn(
        const AuthInitial(),
        onManageServers: () {},
      );

      auditScreen('sign-in, with Manage servers', build: withManageServers);

      auditScreen(
        'sign-in, with Manage servers, scrolled to the end',
        build: withManageServers,
        arrange: settleThenScrollToEnd,
      );

      auditScreen(
        'sign-in failure, with Manage servers, scrolled to the end',
        build: screenIn(
          const AuthFailureInvalidCredentials(),
          onManageServers: () {},
        ),
        arrange: settleThenScrollToEnd,
      );

      auditScreen('no strategies', build: noStrategies);

      auditScreen(
        'no strategies, scrolled to the end',
        build: noStrategies,
        arrange: settleThenScrollToEnd,
      );
    });
  });
}
