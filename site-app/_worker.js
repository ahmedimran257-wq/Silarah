// app.silarah.com: send visitors to Google Play as soon as Silarah's public
// listing exists, and show the "Preparing Play access" page until then.
//
// Every "Android access" button on silarah.com links here, so the day Google
// approves production access the whole site starts opening the Play listing
// without a redeploy. The edge checks the public listing at most every few
// minutes and treats only a real listing page (HTTP 200 that names the package)
// as live; a 404, an error or anything unexpected keeps the holding page.

const PACKAGE = 'com.silarah.app';
const PLAY_LISTING = `https://play.google.com/store/apps/details?id=${PACKAGE}`;
const CHECK_URL = `${PLAY_LISTING}&hl=en&gl=IN`;
const STATUS_KEY = 'https://app.silarah.com/__play-listing-status';
const LIVE_TTL_SECONDS = 3600;
const NOT_LIVE_TTL_SECONDS = 300;

async function checkPlayListing(fetcher = fetch) {
  try {
    const response = await fetcher(CHECK_URL, {
      redirect: 'follow',
      headers: { 'accept-language': 'en-IN,en;q=0.8', 'user-agent': 'Mozilla/5.0 (compatible; SilarahListingCheck/1.0)' },
    });
    if (response.status !== 200) return 'not-live';
    const body = await response.text();
    return body.includes(`id=${PACKAGE}`) && !body.includes('requested URL was not found') ? 'live' : 'not-live';
  } catch {
    return 'not-live';
  }
}

async function listingIsLive(env, ctx) {
  if (env.PLAY_LISTING_STATUS === 'live' || env.PLAY_LISTING_STATUS === 'not-live') {
    return env.PLAY_LISTING_STATUS === 'live'; // Local testing override only.
  }
  const cache = caches.default;
  const key = new Request(STATUS_KEY);
  const cached = await cache.match(key);
  if (cached) return (await cached.text()) === 'live';

  const status = await checkPlayListing();
  const ttl = status === 'live' ? LIVE_TTL_SECONDS : NOT_LIVE_TTL_SECONDS;
  ctx.waitUntil(cache.put(key, new Response(status, { headers: { 'cache-control': `max-age=${ttl}` } })));
  return status === 'live';
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    const isPage = request.method === 'GET' && !url.pathname.startsWith('/assets/') && !/\.[a-z0-9]+$/i.test(url.pathname);
    if (isPage && (await listingIsLive(env, ctx))) {
      return new Response(null, {
        status: 302,
        headers: { location: PLAY_LISTING, 'cache-control': 'no-store', 'referrer-policy': 'strict-origin-when-cross-origin' },
      });
    }
    return env.ASSETS.fetch(request);
  },
};
