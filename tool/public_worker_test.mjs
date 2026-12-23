// node --test tool/public_worker_test.mjs
import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const bytes = await readFile(new URL('../site/_worker.js', import.meta.url));
const { default: worker } = await import('data:text/javascript;base64,' + bytes.toString('base64'));

async function visit(path, { country = 'IN', language = 'en-IN', agent = 'Mobile',
  contentType = 'text/html', host = 'silarah.com' } = {}) {
  const url = 'https://' + host + path;
  const request = new Request(url, {
    headers: { 'Accept-Language': language, 'User-Agent': agent },
  });
  request.cf = { country, regionCode: 'KA' };
  const original = new Response('<body><header>Welcome</header></body>', {
    headers: { 'Content-Type': contentType, 'Content-Security-Policy': "default-src 'self'" },
  });
  let transforms = 0;
  let inserted = '';
  const previous = globalThis.HTMLRewriter;
  globalThis.HTMLRewriter = class {
    on(selector, handler) {
      assert.equal(selector, 'body > header');
      handler.element({ prepend(html) { inserted = html; } });
      return this;
    }
    transform(response) {
      transforms++;
      return response;
    }
  };
  try {
    const response = await worker.fetch(request, { ASSETS: { fetch: async () => original } });
    return { response, original, transforms, inserted };
  } finally {
    if (previous === undefined) delete globalThis.HTMLRewriter;
    else globalThis.HTMLRewriter = previous;
  }
}

test('Indian pages without notices keep the asset stream without HTML parsing', async () => {
  for (const path of ['/', '/ur/', '/hi/', '/guides/muslim-marriage-biodata/']) {
    const { response, original, transforms } = await visit(path);
    assert.equal(transforms, 0);
    assert.equal(response.body, original.body);
    assert.equal(response.headers.get('Cache-Control'), 'private, no-cache');
    assert.equal(response.headers.get('Content-Security-Policy'), "default-src 'self'");
    assert.match(response.headers.get('Vary'), /Accept-Language/i);
  }
});

test('a language suggestion is limited to the English home', async () => {
  for (const language of ['hi', 'ur']) {
    const { inserted, transforms } = await visit('/', { language });
    assert.equal(transforms, 1);
    assert.ok(inserted.includes('href="/' + language + '/"'));
    assert.equal((await visit('/guides/', { language })).transforms, 0);
  }
});

test('availability notice respects direction, with one rewrite for both notices', async () => {
  const { inserted, response } = await visit('/ur/', { country: 'CA' });
  assert.match(inserted, /dir="rtl"/);
  assert.match(inserted, /data-nosnippet/);
  assert.equal(response.headers.get('Cache-Control'), 'private, no-cache');
  const both = await visit('/', { country: 'CA', language: 'hi' });
  assert.equal(both.transforms, 1);
  assert.match(both.inserted, /Canada/);
  assert.ok(both.inserted.includes('href="/hi/"'));
});

test('canonical host, crawler requests and downloads bypass rewriting', async () => {
  const { response } = await visit('/guides/?a=1', { host: 'www.silarah.com' });
  assert.equal(response.status, 301);
  assert.equal(response.headers.get('location'), 'https://silarah.com/guides/?a=1');
  for (const opts of [{ agent: 'Googlebot' }, { contentType: 'application/pdf' }]) {
    const result = await visit('/', { country: 'CA', ...opts });
    assert.equal(result.response, result.original);
    assert.equal(result.transforms, 0);
  }
});
