// Silarah public site worker.
//
// Serves the static site and personalises HTML at the edge using Cloudflare's
// visitor geolocation, without client-side scripts (the CSP stays strict):
// - Outside India: a notice explains that Silarah is open only in India.
// - Hindi or Urdu browsers on the English home page are offered their language.
// Crawlers always receive the unpersonalised page.

const LANGS = ['en', 'hi', 'ur'];

const COPY = {
  en: {
    away: (country) => `Silarah is open only to adults in India for now — it is not yet available in ${country}.`,
    awayFallback: 'Silarah is open only to adults in India for now — it is not yet available where you are.',
    awayLink: 'Why India first',
  },
  hi: {
    away: (country) => `सिलाराह अभी केवल भारत में वयस्कों के लिए उपलब्ध है — ${country} में अभी उपलब्ध नहीं है।`,
    awayFallback: 'सिलाराह अभी केवल भारत में वयस्कों के लिए उपलब्ध है — आपके देश में अभी उपलब्ध नहीं है।',
    awayLink: 'भारत पहले क्यों',
  },
  ur: {
    away: (country) => `سلارہ فی الحال صرف ہندوستان میں بالغوں کے لیے دستیاب ہے — ${country} میں ابھی دستیاب نہیں۔`,
    awayFallback: 'سلارہ فی الحال صرف ہندوستان میں بالغوں کے لیے دستیاب ہے — آپ کے ملک میں ابھی دستیاب نہیں۔',
    awayLink: 'پہلے ہندوستان کیوں',
  },
};

const OFFER = {
  hi: { text: 'यह पेज हिन्दी में भी उपलब्ध है।', link: 'हिन्दी में देखें', href: '/hi/' },
  ur: { text: 'یہ صفحہ اردو میں بھی دستیاب ہے۔', link: 'اردو میں دیکھیں', href: '/ur/' },
};

const BOT = /bot|crawl|spider|slurp|preview|facebookexternalhit|lighthouse|headless/i;

function escapeHtml(value) {
  return String(value).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]);
}

function pageLanguage(pathname) {
  const first = pathname.split('/')[1];
  return LANGS.includes(first) && first !== 'en' ? first : 'en';
}

function preferredOffer(acceptLanguage) {
  for (const part of (acceptLanguage || '').split(',')) {
    const tag = part.split(';')[0].trim().toLowerCase();
    if (tag.startsWith('en')) return null;
    if (tag.startsWith('hi')) return OFFER.hi;
    if (tag.startsWith('ur')) return OFFER.ur;
  }
  return null;
}

function countryName(code, lang) {
  try {
    const name = new Intl.DisplayNames([lang === 'en' ? 'en-IN' : lang], { type: 'region' }).of(code);
    return name && name !== code ? name : null;
  } catch {
    return null;
  }
}

function strip(content, dir) {
  return `<div class="geo-strip" role="note" data-nosnippet${dir ? ` dir="${dir}"` : ''}><div class="shell">${content}</div></div>`;
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (url.hostname === 'www.silarah.com') {
      url.hostname = 'silarah.com';
      return Response.redirect(url.toString(), 301);
    }

    const response = await env.ASSETS.fetch(request);
    const type = response.headers.get('content-type') || '';
    if (request.method !== 'GET' || !type.includes('text/html')) return response;
    if (BOT.test(request.headers.get('user-agent') || '')) {
      return response;
    }

    const cf = request.cf || {};
    const country = (cf.country || '').toUpperCase();
    const lang = pageLanguage(url.pathname);
    const copy = COPY[lang];
    const notes = [];
    if (country && country !== 'IN' && country !== 'XX' && country !== 'T1') {
      const name = countryName(country, lang);
      notes.push(`<span>${escapeHtml(name ? copy.away(name) : copy.awayFallback)}</span><a href="/#roadmap">${escapeHtml(copy.awayLink)}</a>`);
    }
    if (lang === 'en' && url.pathname === '/') {
      const offer = preferredOffer(request.headers.get('accept-language'));
      if (offer) notes.push(`<span>${escapeHtml(offer.text)}</span><a href="${offer.href}">${escapeHtml(offer.link)}</a>`);
    }

    // Most visits need no banner. Preserve the original stream in that
    // case, with the same private cache policy for both variants.
    let personalised = response;
    if (notes.length) {
      const html = strip(notes.join('<i aria-hidden="true">·</i>'), lang === 'ur' ? 'rtl' : '');
      personalised = new HTMLRewriter()
        .on('body > header', { element(el) { el.prepend(html, { html: true }); } })
        .transform(response);
    }
    const headers = new Headers(personalised.headers);
    headers.set('Cache-Control', 'private, no-cache');
    headers.append('Vary', 'Accept-Language');
    return new Response(personalised.body, { status: personalised.status, statusText: personalised.statusText, headers });
  },
};
