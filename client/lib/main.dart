import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'config/supabase_config.dart';
import 'providers/skim_providers.dart';
import 'screens/auth_screen.dart';
import 'screens/home_shell.dart';
import 'theme/skim_theme.dart';
import 'widgets/theme_mode_button.dart';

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

class SkimSciApp extends ConsumerWidget {
  const SkimSciApp({super.key, required this.isConfigured});

  final bool isConfigured;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider);

    return MaterialApp(
      title: 'skim.sci',
      debugShowCheckedModeBanner: false,
      theme: SkimTheme.light(),
      darkTheme: SkimTheme.dark(),
      themeMode: themeMode,
      themeAnimationDuration: const Duration(milliseconds: 220),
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

  static const String _cliSnippet = 'flutter run -d windows \\\n'
      '  --dart-define=SUPABASE_URL=https://YOUR_PROJECT.supabase.co \\\n'
      '  --dart-define=SUPABASE_ANON_KEY=YOUR_ANON_KEY';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final skimColors = SkimColors.of(context);

    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: <Widget>[
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 56, 24, 24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 620),
                  child: Card(
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: skimColors.accentGradient,
                          ),
                          child: const SizedBox(height: 2),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(28),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                children: <Widget>[
                                  Container(
                                    width: 40,
                                    height: 40,
                                    decoration: BoxDecoration(
                                      color: skimColors.elevatedBg,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(
                                        color: skimColors.glowBorder,
                                      ),
                                    ),
                                    child: Icon(
                                      Icons.settings_suggest_outlined,
                                      size: 22,
                                      color: scheme.primary,
                                    ),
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
                                padding: const EdgeInsets.fromLTRB(
                                  14,
                                  10,
                                  10,
                                  14,
                                ),
                                decoration: BoxDecoration(
                                  color: skimColors.elevatedBg,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: skimColors.border),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Row(
                                      children: <Widget>[
                                        Text(
                                          'POWER SHELL / CLI',
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                            fontFamily:
                                                SkimTheme.monoFontFamily,
                                            letterSpacing: 0.8,
                                          ),
                                        ),
                                        const Spacer(),
                                        IconButton(
                                          tooltip: 'Copy command',
                                          visualDensity: VisualDensity.compact,
                                          iconSize: 17,
                                          onPressed: () async {
                                            await Clipboard.setData(
                                              const ClipboardData(
                                                text: _cliSnippet,
                                              ),
                                            );
                                            if (!context.mounted) return;
                                            ScaffoldMessenger.of(context)
                                                .showSnackBar(
                                              const SnackBar(
                                                content: Text(
                                                  'Copied launch command to clipboard.',
                                                ),
                                                duration: Duration(seconds: 2),
                                              ),
                                            );
                                          },
                                          icon: const Icon(Icons.copy_rounded),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    SelectableText(
                                      _cliSnippet,
                                      style: TextStyle(
                                        fontFamily: SkimTheme.monoFontFamily,
                                        fontSize: 12.5,
                                        height: 1.45,
                                        color: scheme.onSurface,
                                      ),
                                    ),
                                  ],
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
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const Positioned(
              top: 12,
              right: 16,
              child: ThemeModeButton(),
            ),
          ],
        ),
      ),
    );
  }
}
