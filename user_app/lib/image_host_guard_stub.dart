/// Web: the browser sandbox exposes no DNS resolution API, so a
/// rebinding check cannot run here; the literal private-host check,
/// HTTPS-only, no-redirect, size and content-type caps still apply,
/// and the browser itself blocks most private-network subresource
/// fetches from a public page (Private Network Access).
Future<bool> imageHostResolvesToPrivate(String host) async => false;
