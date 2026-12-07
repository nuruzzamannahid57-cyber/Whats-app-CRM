function normalizeHostname(host: string | undefined): { hostname: string; host: string } | null {
  if (!host) return null;
  try {
    const parsed = new URL(`http://${host}`);
    if (parsed.username || parsed.password || parsed.pathname !== '/' || parsed.search || parsed.hash) {
      return null;
    }
    return { hostname: parsed.hostname.toLowerCase(), host: parsed.host };
  } catch {
    return null;
  }
}

function normalizeAllowedHosts(raw: string | undefined): Set<string> {
  return new Set(
    (raw ?? '')
      .split(',')
      .map((host) => normalizeHostname(host.trim())?.hostname)
      .filter((host): host is string => Boolean(host))
  );
}

/** Resolve a trusted origin for an invite link; never guess a public domain. */
export function resolveInviteBaseUrl(
  request: Request,
  options: { siteUrl?: string; allowedHosts?: string } = {}
): string | null {
  const configured = options.siteUrl?.trim();
  if (configured) {
    try {
      const url = new URL(configured);
      if (
        (url.protocol === 'https:' || url.protocol === 'http:') &&
        !url.username &&
        !url.password
      ) {
        return configured.replace(/\/+$/, '');
      }
    } catch {
      return null;
    }
    return null;
  }

  const allowedHosts = normalizeAllowedHosts(options.allowedHosts);
  if (allowedHosts.size === 0) return null;

  const forwardedHost = request.headers
    .get('x-forwarded-host')
    ?.split(',')[0]
    ?.trim();
  const forwarded = normalizeHostname(forwardedHost);
  if (forwarded && allowedHosts.has(forwarded.hostname)) {
    const requestedProto = request.headers
      .get('x-forwarded-proto')
      ?.split(',')[0]
      ?.trim()
      ?.toLowerCase();
    const protocol = requestedProto === 'http' ? 'http' : 'https';
    return `${protocol}://${forwarded.host}`;
  }

  const host = normalizeHostname(request.headers.get('host')?.trim() ?? undefined);
  if (host && allowedHosts.has(host.hostname)) {
    const requestProtocol = new URL(request.url).protocol;
    const protocol = requestProtocol === 'http:' ? 'http' : 'https';
    return `${protocol}://${host.host}`;
  }

  return null;
}
