import 'dart:ui';

import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api/douban_client.dart';
import 'auth/douban_api_credentials.dart';
import 'auth/douban_account_controller.dart';
import 'auth/douban_auth_client.dart';
import 'auth/douban_login_callback.dart';
import 'auth/douban_login_flow.dart';
import 'auth/douban_session.dart';
import 'data/fake_repository.dart';
import 'data/local_lists.dart';
import 'data/repository.dart';
import 'data/settings.dart';
import 'ui/adaptive_scaffold.dart';
import 'ui/douban_login_callback_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SettingsStore.instance.init();
  await LocalLists.instance.init();
  final hasApiKeys = doubanApiKey.isNotEmpty && doubanApiSecret.isNotEmpty;
  final sessionStorage = FlutterSecureDoubanSessionStorage();
  final authClient = DoubanAuthClient(
    storage: sessionStorage,
    credentials: const DoubanOAuthCredentials.fromEnvironment(),
  );
  late final DoubanAccountController accountController;
  final doubanClient = DoubanClient(
    accessTokenProvider: () => accountController.getAccessTokenForApi(),
  );
  accountController = DoubanAccountController(
    loginFlow: DoubanLoginFlow(storage: sessionStorage),
    authClient: authClient,
    loadCurrentUser: hasApiKeys
        ? (accessToken) =>
            doubanClient.fetchCurrentUser(accessToken: accessToken)
        : null,
  );
  await accountController.load();
  runApp(DouyaApp(
    accountController: accountController,
    doubanClient: doubanClient,
  ));
}

/// Desktop mouse drag for every scrollable. The framework's
/// default dragDevices has no mouse, so horizontal rows (and
/// vertical lists) could not be dragged with a mouse; this adds
/// mouse to the defaults and leaves everything else untouched.
/// Plain wheel still scrolls vertically (Shift+wheel flips to
/// horizontal, as the framework provides); the rows that also get
/// arrows and a scrollbar use HScrollRow (task 2 of the 7-task plan).
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.unknown,
      };
}

/// Repository selection uses the public Frodo app credentials by default:
///   non-empty defaults/overrides -> RealDoubanRepository, live network data
///   an explicitly empty key or secret override -> FakeDoubanRepository
///     (offline sample data)
/// This is why the v0.1 Android APK never hit the network even though
/// INTERNET was already declared: it was hard-wired to Fake. From v0.2
/// on, builds use the APIs shipped with the app unless explicitly disabled.
class DouyaApp extends StatelessWidget {
  const DouyaApp({super.key, this.accountController, this.doubanClient});

  final DoubanAccountController? accountController;
  final DoubanClient? doubanClient;

  @override
  Widget build(BuildContext context) {
    final hasKeys = doubanApiKey.isNotEmpty && doubanApiSecret.isNotEmpty;
    final client = doubanClient ??
        DoubanClient(
          accessTokenProvider: () => accountController?.getAccessTokenForApi(),
        );
    final DoubanRepository repository =
        hasKeys ? RealDoubanRepository(client) : const FakeDoubanRepository();
    Widget home() => AdaptiveScaffold(
          repository: repository,
          accountController: accountController,
        );
    Route<void> callbackRoute(Uri uri, RouteSettings settings) =>
        MaterialPageRoute<void>(
          settings: settings,
          builder: (_) => DoubanLoginCallbackPage(
            uri: uri,
            accountController: accountController!,
          ),
        );
    return AnimatedBuilder(
      animation: SettingsStore.instance,
      builder: (context, _) => DynamicColorBuilder(
        builder: (lightDynamic, darkDynamic) {
          final settings = SettingsStore.instance;
          // Dynamic color only exists where the OS provides it
          // (Android 12+); elsewhere the schemes are null and the
          // seed color is used, dynamic setting or not.
          final lightScheme = settings.dynamicColor && lightDynamic != null
              ? lightDynamic
              : ColorScheme.fromSeed(
                  seedColor: settings.seedColor,
                  brightness: Brightness.light,
                );
          final darkScheme = settings.dynamicColor && darkDynamic != null
              ? darkDynamic
              : ColorScheme.fromSeed(
                  seedColor: settings.seedColor,
                  brightness: Brightness.dark,
                );
          final useDynamic = settings.dynamicColor && lightDynamic != null;
          return MaterialApp(
            title: 'douya',
            debugShowCheckedModeBanner: false,
            scrollBehavior: const AppScrollBehavior(),
            navigatorKey: appNavigatorKey,
            onGenerateInitialRoutes: (initialRouteName) {
              final routes = <Route<void>>[
                MaterialPageRoute<void>(builder: (_) => home()),
              ];
              final callbackUri =
                  DoubanLoginCallback.uriFromFlutterRoute(initialRouteName);
              if (callbackUri != null && accountController != null) {
                routes.add(callbackRoute(
                  callbackUri,
                  RouteSettings(name: initialRouteName),
                ));
              }
              return routes;
            },
            onGenerateRoute: (settings) {
              final callbackUri =
                  DoubanLoginCallback.uriFromFlutterRoute(settings.name);
              if (callbackUri == null || accountController == null) return null;
              return callbackRoute(callbackUri, settings);
            },
            onUnknownRoute: (_) =>
                MaterialPageRoute<void>(builder: (_) => home()),
            theme: ThemeData(
              colorScheme: lightScheme,
              // The paper background is douya's own look; it only
              // applies to the seed-color theme, not the dynamic one.
              scaffoldBackgroundColor:
                  useDynamic ? null : const Color(0xFFF7F5F0),
              useMaterial3: true,
            ),
            darkTheme: ThemeData(
              colorScheme: darkScheme,
              useMaterial3: true,
            ),
            themeMode: settings.themeMode,
            // App-wide shortcuts. They sit above the Navigator (the
            // builder wraps it), so they work on pushed pages too, and
            // act through appNavigatorKey because Navigator.of cannot
            // see a Navigator below this widget. A focused text field
            // consumes '/' itself, so typing a slash never opens
            // search; the video page consumes Esc/Space/arrows/F while
            // fullscreen, so Esc there exits fullscreen first.
            builder: (context, child) => CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.slash): () =>
                    openSearchPage(repository),
                const SingleActivator(LogicalKeyboardKey.escape): () =>
                    appNavigatorKey.currentState?.maybePop(),
                const SingleActivator(LogicalKeyboardKey.keyR, control: true):
                    requestDiscoverRefresh,
                const SingleActivator(LogicalKeyboardKey.keyR, meta: true):
                    requestDiscoverRefresh,
              },
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(settings.fontScale),
                ),
                child: child ?? const SizedBox.shrink(),
              ),
            ),
            home: home(),
          );
        },
      ),
    );
  }
}
