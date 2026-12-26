const List<String> dnsBlockLevelNames = [
  'Off',
  'Light',
  'Normal',
  'Pro',
  'Pro++',
  'Ultimate',
];

/// Domain list file names for each level (index 0 is unused since level 0 = Off).
///
/// Upstream retired the flat `domains/` tree. The bare-domain-per-line
/// equivalent now lives under `wildcard/` with an `-onlydomains` suffix.
/// Not the plain `wildcard/*.txt` files: those prefix every entry with
/// `*.`, which the parser would take literally.
const List<String?> _levelFiles = [
  null, // 0: Off
  'wildcard/light-onlydomains.txt', // 1: Light
  'wildcard/multi-onlydomains.txt', // 2: Normal
  'wildcard/pro-onlydomains.txt', // 3: Pro
  'wildcard/pro.plus-onlydomains.txt', // 4: Pro++
  'wildcard/ultimate-onlydomains.txt', // 5: Ultimate
];

/// Mirror base URLs tried in order on failure.
const List<String> _mirrorBaseUrls = [
  'https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/',
  'https://gitlab.com/hagezi/mirror/-/raw/main/dns-blocklists/',
  'https://codeberg.org/hagezi/mirror2/raw/branch/main/dns-blocklists/',
];

/// Full mirror URLs tried, in order, for [level]. Empty for level 0 (Off)
/// and for out-of-range levels.
List<String> dnsMirrorUrlsForLevel(int level) {
  if (level < 1 || level >= _levelFiles.length) return const <String>[];
  final path = _levelFiles[level];
  if (path == null) return const <String>[];
  return hageziMirrorUrls(path);
}

/// [path] under each Hagezi mirror, in the order they are tried.
List<String> hageziMirrorUrls(String path) =>
    [for (final base in _mirrorBaseUrls) '$base$path'];
