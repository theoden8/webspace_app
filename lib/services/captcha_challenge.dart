const _captchaDomains = [
  'challenges.cloudflare.com',
  'hcaptcha.com',
];

/// Exactly the hosts serving reCAPTCHA: their subdomains include hosts of
/// uploaded HTML, such as `storage.googleapis.com` (SEC-042).
const _recaptchaHosts = {
  'www.google.com', 'google.com', 'www.recaptcha.net', 'recaptcha.net',
  'www.gstatic.com',
};

bool _matchesDomain(String host, {required String domain}) =>
    host == domain || host.endsWith('.$domain');

/// Whether [host] is the site at [siteUrl] or one of its subdomains, or
/// the site is a subdomain of it.
bool sameSite(String host, {required String? siteUrl}) {
  final siteHost = siteUrl == null ? '' : (Uri.tryParse(siteUrl)?.host ?? '');
  if (siteHost.isEmpty) return false;
  return _matchesDomain(host, domain: siteHost) ||
      _matchesDomain(siteHost, domain: host);
}

/// A captcha URL loads in place and may open the verification popup, so
/// the Cloudflare path markers, which any origin can put in a path, count
/// only on the site's own domain ([siteUrl]); Cloudflare serves the
/// interstitial from the protected origin itself (CAPTCHA-010).
bool isCaptchaChallenge(String url, {String? siteUrl}) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  final host = uri.host;
  if (host.isEmpty) return false;
  // Exact captcha domains (hcaptcha, Cloudflare challenges, which is also
  // where the Turnstile widget iframe is served from).
  if (_captchaDomains.any((d) => _matchesDomain(host, domain: d))) {
    return true;
  }
  // Match the PATH only: a substring test on the whole URL let any origin
  // claim a challenge with an attacker-chosen query or fragment
  // (`https://evil.example/x?cf-turnstile`).
  if ((uri.path.contains('/cdn-cgi/challenge-platform') ||
          uri.path.contains('cf-turnstile')) &&
      sameSite(host, siteUrl: siteUrl)) {
    return true;
  }
  if (uri.path.startsWith('/recaptcha/') &&
      _recaptchaHosts.contains(host.toLowerCase())) {
    return true;
  }
  return false;
}
