import 'dart:typed_data';

import '../models/skim_models.dart';
import '../providers/skim_providers.dart';

class VpnFetchOutcome {
  const VpnFetchOutcome({
    required this.workId,
    required this.fetched,
    this.bytes,
    this.isPdf = true,
    this.source = 'bibsam_institutional',
    this.detail = '',
    this.skipReason,
  });

  final String workId;
  final bool fetched;
  final Uint8List? bytes;
  final bool isPdf;
  final String source;
  final String detail;
  final String? skipReason;
}

bool get isNativeVpnFetchSupported => false;

Future<VpnFetchOutcome> fetchWorkFulltextOverVpn({
  required Work work,
  required LocalTdmCredentials credentials,
  String unpaywallEmail = '',
}) async {
  return VpnFetchOutcome(
    workId: work.id,
    fetched: false,
    skipReason: 'Native VPN fetching requires the Windows desktop app.',
  );
}
