import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/history/history_screen.dart';
import '../features/home/home_screen.dart';
import '../features/pairing/node_events.dart';
import '../features/settings/settings_screen.dart';
import '../features/web_share/web_share_screen.dart';
import 'theme.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>();

GoRouter buildRouter() => GoRouter(
      navigatorKey: rootNavigatorKey,
      routes: [
        GoRoute(path: '/', builder: (_, _) => const HomeScreen()),
        GoRoute(path: '/device/:id', builder: (_, s) => HomeScreen(selectedId: s.pathParameters['id'])),
        GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
        GoRoute(path: '/history', builder: (_, _) => const HistoryScreen()),
        GoRoute(path: '/web', builder: (_, _) => const WebShareScreen()),
      ],
    );

class FerryApp extends ConsumerStatefulWidget {
  const FerryApp({super.key});
  @override
  ConsumerState<FerryApp> createState() => _FerryAppState();
}

class _FerryAppState extends ConsumerState<FerryApp> {
  late final GoRouter _router = buildRouter();

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Ferry',
      debugShowCheckedModeBanner: false,
      theme: ferryTheme(Brightness.light),
      darkTheme: ferryTheme(Brightness.dark),
      routerConfig: _router,
      builder: (context, child) => NodeEventListener(
        navigatorKey: rootNavigatorKey,
        router: _router,
        child: child ?? const SizedBox.shrink(),
      ),
    );
  }
}
