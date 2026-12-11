import 'package:hive/hive.dart';

/// Which branch / camp a SERVER account belongs to when its saved branch is wrong
/// (user, 2026-12-11: "the server falling back to Sialkot for Karachi … Saddar and Haji Camp").
///
/// The Haji Camp server account (`haji@server.com`) is saved as Sialkot in the cloud, and the
/// server's branch is locked to its account's branch (§4zz-q), so that PC ran as Sialkot and
/// refused every Karachi desk. Saddar, Haji Camp and Kapaya are Karachi's camps only, so:
/// a server account whose e-mail / username / name names one of them, or a server PC whose
/// saved "Server location" camp is one of them, is Karachi whatever its record says.
/// Only server-role accounts; other accounts keep their saved branch.
class ServerAccountBranch {
  ServerAccountBranch._();

  /// Setting the server screen saves for the camp this PC serves.
  static const String siteCampKey = 'server_site_camp';

  static bool isServerAccount(Map? account) =>
      account != null && (account['role'] ?? '').toString().toLowerCase().contains('server');

  /// 'haji_camp' / 'saddar' when [text] names a Karachi camp, else null.
  static String? karachiCampIn(String? text) {
    final s = (text ?? '').toLowerCase();
    if (s.isEmpty) return null;
    if (s.contains('haji') || s.contains('hajicamp')) return 'haji_camp';
    if (s.contains('saddar') || s.contains('sadar') || s.contains('kapaya') || s.contains('kapayya')) return 'saddar';
    return null;
  }

  /// Karachi camp named by the account itself (e-mail name, username, name), or null.
  static String? campNamedBy(Map? account) {
    if (!isServerAccount(account)) return null;
    final email = (account!['email'] ?? '').toString().toLowerCase();
    final local = email.contains('@') ? email.split('@').first : email;
    for (final v in [local, account['username'], account['usernameLower'], account['name'], account['displayName']]) {
      final c = karachiCampIn(v?.toString());
      if (c != null) return c;
    }
    return null;
  }

  /// Karachi camp saved as this PC's server location, or null.
  static String? savedSiteCamp() {
    try {
      if (Hive.isBoxOpen('app_settings')) {
        return karachiCampIn(Hive.box('app_settings').get(siteCampKey)?.toString());
      }
    } catch (_) {}
    return null;
  }

  /// The Karachi camp this server account serves, or null when nothing points to Karachi.
  static String? karachiCampFor(Map? account, {String? siteCamp}) {
    if (!isServerAccount(account)) return null;
    return campNamedBy(account) ?? (siteCamp != null ? karachiCampIn(siteCamp) : savedSiteCamp());
  }

  /// The branch to use for a server account: 'karachi' when it serves a Karachi camp,
  /// otherwise [savedBranch] unchanged.
  static String branchFor(Map? account, String savedBranch, {String? siteCamp}) {
    if (karachiCampFor(account, siteCamp: siteCamp) == null) return savedBranch;
    return 'karachi';
  }
}
