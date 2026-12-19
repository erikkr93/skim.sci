import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config/supabase_config.dart';
import 'providers/skim_providers.dart';
import 'screens/auth_screen.dart';
import 'screens/home_shell.dart';
import 'theme/skim_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final configured = SupabaseConfig.isConfigured;
  if (configured) {
    await Supabase.initialize(
      url: SupabaseConfig.url,
      publishableKey: SupabaseConfig.anonKey,
    );
  }

  runApp(
    ProviderScope(
      child: SkimSciApp(isConfigured: configured),
    ),
  );
}

class SkimSciApp extends StatelessWidget {
  const SkimSciApp({super.key, required this.isConfigured});

  final bool isConfigured;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'skim.sci',
      debugShowCheckedModeBanner: false,
      theme: SkimTheme.light(),
      darkTheme: SkimTheme.dark(),
      themeMode: ThemeMode.system,
      home: isConfigured ? const _AuthGate() : const _SetupInstructionsScreen(),
    );
  }
}

class _AuthGate extends ConsumerWidget {
  const _AuthGate();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(currentUserProvider);
    if (user == null) {
      return const AuthScreen();
    }
    return const HomeShell();
  }
}

class _SetupInstructionsScreen extends StatelessWidget {
  const _SetupInstructionsScreen();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(28),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            Icons.settings_suggest_outlined,
                            size: 32,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              'Configure Supabase to launch skim.sci',
                              style: theme.textTheme.titleLarge,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'This build was launched without valid SUPABASE_URL '
                        'and SUPABASE_ANON_KEY compile-time defines. Pass them '
                        'with --dart-define when running or building the app:',
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const SelectableText(
                          'flutter run -d windows \\\n'
                          '  --dart-define=SUPABASE_URL=https://YOUR_PROJECT.supabase.co \\\n'
                          '  --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY',
                          style: TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 13,
                          ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'See client/README.md for Android, iOS, Web, and Windows build instructions.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
