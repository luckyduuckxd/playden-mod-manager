import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app_services.dart';
import 'services/download_manager.dart';
import 'services/logger.dart';
import 'ui/app_shell.dart';
import 'ui/theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PlayDenApp());
}

class PlayDenApp extends StatefulWidget {
  const PlayDenApp({super.key});

  @override
  State<PlayDenApp> createState() => _PlayDenAppState();
}

class _PlayDenAppState extends State<PlayDenApp> {
  late final Future<AppServices> _servicesFuture;

  @override
  void initState() {
    super.initState();
    _servicesFuture = AppServices.create();
  }

  Widget _app(Widget home) => MaterialApp(
        title: 'PlayDen Mod Manager',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark(),
        darkTheme: AppTheme.dark(),
        themeMode: ThemeMode.dark,
        home: home,
      );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AppServices>(
      future: _servicesFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return _app(_StartupError(error: snapshot.error.toString()));
        }
        final services = snapshot.data;
        if (services == null) {
          return _app(const _SplashScreen());
        }
        // Providers must sit above MaterialApp's Navigator so dialogs, bottom
        // sheets and pushed routes (which are built in the root Overlay) can
        // still read controllers and services from the widget tree.
        return MultiProvider(
          providers: [
            Provider<AppServices>.value(value: services),
            ChangeNotifierProvider<AppLogger>.value(value: services.logger),
            ChangeNotifierProvider<DownloadManager>.value(value: services.downloads),
            ChangeNotifierProvider.value(value: services.connectionController),
            ChangeNotifierProvider.value(value: services.gamesController),
            ChangeNotifierProvider.value(value: services.browseController),
            ChangeNotifierProvider.value(value: services.installController),
            ChangeNotifierProvider.value(value: services.libraryController),
            ChangeNotifierProvider.value(value: services.profilesController),
            ChangeNotifierProvider.value(value: services.activityController),
          ],
          child: _app(HomeShell(services: services)),
        );
      },
    );
  }
}

class _SplashScreen extends StatelessWidget {
  const _SplashScreen();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 86,
              height: 86,
              decoration: BoxDecoration(
                gradient: const LinearGradient(colors: [AppColors.primary, AppColors.secondary], begin: Alignment.topLeft, end: Alignment.bottomRight),
                borderRadius: BorderRadius.circular(24),
                boxShadow: [BoxShadow(color: AppColors.primary.withValues(alpha: 0.35), blurRadius: 32, offset: const Offset(0, 10))],
              ),
              child: const Icon(Icons.widgets_rounded, size: 44, color: Color(0xFF08101C)),
            ),
            const SizedBox(height: 22),
            const Text('PlayDen Mod Manager', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: -0.4)),
            const SizedBox(height: 18),
            const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3)),
          ],
        ),
      ),
    );
  }
}

class _StartupError extends StatelessWidget {
  const _StartupError({required this.error});

  final String error;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline_rounded, size: 54, color: AppColors.danger),
                const SizedBox(height: 16),
                const Text('PlayDen Mod Manager could not start', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w700), textAlign: TextAlign.center),
                const SizedBox(height: 10),
                SelectableText(error, style: const TextStyle(color: AppColors.textMuted), textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
