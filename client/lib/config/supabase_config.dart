/// Compile-time Supabase configuration injected via `--dart-define`.
class SupabaseConfig {
  const SupabaseConfig._();

  static const String url = String.fromEnvironment('SUPABASE_URL');
  static const String anonKey = String.fromEnvironment('SUPABASE_ANON_KEY');
  static const String fulltextBucket = 'paper-fulltext';

  /// Returns `true` when both URL and anon key look usable.
  static bool get isConfigured {
    final trimmedUrl = url.trim();
    final trimmedKey = anonKey.trim();
    if (trimmedUrl.isEmpty || trimmedKey.isEmpty) {
      return false;
    }
    if (trimmedUrl.contains('example.supabase.co') ||
        trimmedUrl.contains('placeholder.supabase.co') ||
        trimmedKey.contains('placeholder')) {
      return false;
    }
    final uri = Uri.tryParse(trimmedUrl);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }
}
