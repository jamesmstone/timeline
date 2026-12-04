import { describe, expect, test } from "bun:test";
import { fetchOrigin, handle } from "./index.js";

const BASE = "https://timeline.jamesst.one";

function fakeCache() {
  const store = new Map();
  return {
    store,
    async match(req) {
      const hit = store.get(req.url);
      return hit?.clone();
    },
    async put(req, res) {
      store.set(req.url, res);
    },
  };
}

function run(path, { method = "GET", origin, cache = fakeCache(), headers } = {}) {
  const pending = [];
  const request = new Request(BASE + path, { method, headers });
  return handle(request, {
    fetchOrigin: origin,
    cache,
    waitUntil: (p) => pending.push(p),
  }).then(async (res) => {
    await Promise.all(pending);
    return { res, cache };
  });
}

const svg = () =>
  new Response("<svg/>", {
    headers: { "Content-Type": "image/svg+xml; charset=utf-8", "Cache-Control": "public, max-age=60, s-maxage=300" },
  });
const down = () => new Response("bad", { status: 502 });
const boom = () => Promise.reject(new Error("timeout"));

describe("passthrough", () => {
  test("origin headers and body come back untouched", async () => {
    const { res } = await run("/embed.svg", { origin: svg });
    expect(res.status).toBe(200);
    expect(res.headers.get("Cache-Control")).toBe("public, max-age=60, s-maxage=300");
    expect(res.headers.get("Content-Type")).toBe("image/svg+xml; charset=utf-8");
    expect(await res.text()).toBe("<svg/>");
  });

  test("origin 404 and no-store routes pass through and are not kept", async () => {
    const { res, cache } = await run("/nope", {
      origin: () => new Response("not found", { status: 404 }),
    });
    expect(res.status).toBe(404);
    expect(cache.store.size).toBe(0);
  });

  test("only GET and HEAD are allowed", async () => {
    const { res } = await run("/sql", { method: "POST", origin: svg });
    expect(res.status).toBe(405);
    expect(res.headers.get("Allow")).toBe("GET, HEAD");
  });
});

describe("redirects", () => {
  test("origin 3xx reaches the client unfollowed", async () => {
    const seen = [];
    const doFetch = async (req) => {
      seen.push(req.redirect);
      return new Response(null, { status: 301, headers: { Location: "https://timeline.jamesst.one/x/" } });
    };
    const { res } = await run("/x", { origin: (r) => fetchOrigin(r, doFetch) });
    expect(seen).toEqual(["manual"]);
    expect(res.status).toBe(301);
    expect(res.headers.get("Location")).toBe("https://timeline.jamesst.one/x/");
  });
});

describe("last good copy", () => {
  test("a good embed is kept under a separate key", async () => {
    const { cache } = await run("/embed.svg?layout=vertical", { origin: svg });
    expect([...cache.store.keys()]).toEqual([`${BASE}/__stale/embed.svg?layout=vertical`]);
  });

  test("an origin 5xx serves the last good embed", async () => {
    const cache = fakeCache();
    await run("/embed.svg", { origin: svg, cache });
    const { res } = await run("/embed.svg", { origin: down, cache });
    expect(res.status).toBe(200);
    expect(res.headers.get("X-Timeline-Stale")).toBe("1");
    expect(res.headers.get("Content-Type")).toBe("image/svg+xml; charset=utf-8");
    expect(await res.text()).toBe("<svg/>");
  });

  test("an origin timeout serves the last good copy, and HEAD gets no body", async () => {
    const cache = fakeCache();
    await run("/api/music.json", {
      origin: () => new Response("[]", { headers: { "Content-Type": "application/json" } }),
      cache,
    });
    const { res } = await run("/api/music.json", { method: "HEAD", origin: boom, cache });
    expect(res.status).toBe(200);
    expect(await res.text()).toBe("");
  });

  test("with nothing kept, a 5xx is returned and a timeout is a 502", async () => {
    expect((await run("/embed.svg", { origin: down })).res.status).toBe(502);
    const { res } = await run("/embed.svg", { origin: boom });
    expect(res.status).toBe(502);
    expect(res.headers.get("Cache-Control")).toBe("no-store");
  });

  test("copies are per query string", async () => {
    const cache = fakeCache();
    await run("/embed.svg?layout=vertical", { origin: svg, cache });
    const { res } = await run("/embed.svg?layout=horizontal", { origin: down, cache });
    expect(res.status).toBe(502);
  });

  test("HTML, /sql, wrong content types, ranges and long queries are never kept", async () => {
    const html = () => new Response("<p>", { headers: { "Content-Type": "text/html" } });
    for (const [path, origin, headers] of [
      ["/", html],
      ["/sql?q=select+1", html],
      ["/embed.svg", html],
      ["/embed.svg", svg, { Range: "bytes=0-9" }],
      [`/embed.svg?x=${"a".repeat(300)}`, svg],
      ["/api/a/b.json", svg],
    ]) {
      const { cache } = await run(path, { origin, headers });
      expect(cache.store.size).toBe(0);
    }
  });
});
