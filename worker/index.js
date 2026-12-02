// Edge Worker for timeline.jamesst.one. The route sits on the existing proxied
// record, so fetch(request) reaches the unchanged origin (Caddy on sgp, then
// duckweb on hermanii); nothing here can name another upstream.

// Renders are slow cold (2.5s to 14s), so the ceiling is generous.
const ORIGIN_TIMEOUT_MS = 25_000;
const STALE_TTL_S = 86_400;
const MAX_QUERY = 256;

// Idempotent, public, and worth keeping a last good copy of.
const STALE_TYPES = [
  [/^\/embed\.svg$/, "image/svg+xml"],
  [/^\/lanes\.svg$/, "image/svg+xml"],
  [/^\/api\/[a-z0-9_-]+\.json$/, "application/json"],
];

function staleType(url) {
  if (url.search.length > MAX_QUERY) return null;
  return STALE_TYPES.find(([re]) => re.test(url.pathname))?.[1] ?? null;
}

// A separate key space, so a stale copy is never mistaken for a fresh cache hit.
function staleKey(url) {
  return new Request(`${url.origin}/__stale${url.pathname}${url.search}`);
}

export async function handle(request, { fetchOrigin, cache, waitUntil }) {
  if (request.method !== "GET" && request.method !== "HEAD") {
    return new Response("Method Not Allowed", {
      status: 405,
      headers: { Allow: "GET, HEAD", "Cache-Control": "no-store" },
    });
  }

  const url = new URL(request.url);
  const type = request.headers.has("Range") ? null : staleType(url);

  let upstream;
  try {
    upstream = await fetchOrigin(request);
  } catch (error) {
    console.error("timeline origin fetch failed:", String(error));
  }

  if (upstream && upstream.status < 500) {
    const ok =
      upstream.status === 200 &&
      type !== null &&
      request.method === "GET" &&
      (upstream.headers.get("Content-Type") ?? "").startsWith(type);
    if (ok) waitUntil(keep(cache, url, upstream.clone(), type));
    return upstream;
  }

  const stale = type ? await cache.match(staleKey(url)) : undefined;
  if (stale) {
    const headers = new Headers(stale.headers);
    headers.set("Cache-Control", "public, max-age=60");
    headers.set("X-Timeline-Stale", "1");
    return new Response(request.method === "HEAD" ? null : stale.body, {
      status: 200,
      headers,
    });
  }

  if (upstream) return upstream;
  return new Response("Bad Gateway", {
    status: 502,
    headers: { "Cache-Control": "no-store" },
  });
}

async function keep(cache, url, response, type) {
  const headers = new Headers({
    "Content-Type": response.headers.get("Content-Type") ?? type,
    "Cache-Control": `public, max-age=${STALE_TTL_S}`,
  });
  const nosniff = response.headers.get("X-Content-Type-Options");
  if (nosniff) headers.set("X-Content-Type-Options", nosniff);
  try {
    await cache.put(
      staleKey(url),
      new Response(response.body, { status: 200, headers }),
    );
  } catch (error) {
    console.error("timeline stale store failed:", String(error));
  }
}

export function fetchOrigin(request, doFetch = fetch) {
  return doFetch(
    new Request(request, {
      signal: AbortSignal.timeout(ORIGIN_TIMEOUT_MS),
      redirect: "manual",
    }),
  );
}

export default {
  fetch(request, _env, ctx) {
    return handle(request, {
      fetchOrigin: (r) => fetchOrigin(r),
      cache: caches.default,
      waitUntil: (p) => ctx.waitUntil(p),
    });
  },
};
