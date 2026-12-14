// Browser check of a password-protected link: open the short link, submit the
// password form and land on the original URL. curl in tests/e2e.sh does not
// enforce Content-Security-Policy, real browsers do: Chrome and Safari check
// the 302 after the form post against form-action, Firefox does not.
//
//   make test-browser
//
// Creates its own user and links, so it can be repeated on the same stack.
// The original URL is answered by the browser itself, no internet is needed.
import { chromium, firefox, webkit } from 'playwright';

const APP = process.env.APP_URL ?? 'http://localhost:8080';
const SHORT = process.env.SHORT_URL_BASE ?? 'http://localhost:8081';
const RUN = `${Date.now()}${Math.floor(Math.random() * 1000)}`;
const TARGET = 'https://example.com/browser-check';
const PASSWORD = 'open-sesame';

async function post(path, body, headers) {
  const res = await fetch(APP + path, { method: 'POST', headers, body: JSON.stringify(body) });
  const text = await res.text();
  if (!res.ok) throw new Error(`POST ${path}: ${res.status} ${text.slice(0, 300)}`);
  return JSON.parse(text);
}

// Auth checks CSRF like a browser sends it: exact Origin and X-CSRF-Protection.
const browserHeaders = { 'Content-Type': 'application/json', Origin: APP, 'X-CSRF-Protection': '1' };
const user = { username: `e2e_browser_${RUN}`, password: `e2e-password-${RUN}-long` };
await post('/api/v1/auth/register', user, browserHeaders);
const { access_token: token } = await post('/api/v1/auth/login', user, browserHeaders);
const apiHeaders = { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` };

let failed = 0;
console.log('\nPassword link in browsers');
for (const type of [chromium, webkit, firefox]) {
  const name = type.name();
  const code = `Pw${name}${RUN}`;
  await post('/api/v1/links', { original_url: TARGET, short_code: code, password: PASSWORD }, apiHeaders);

  const browser = await type.launch();
  const page = await browser.newPage();
  await page.route(`${TARGET}**`, (route) => route.fulfill({ contentType: 'text/plain', body: 'original URL reached' }));
  const cspErrors = [];
  page.on('console', (msg) => {
    if (/content security policy|form-action/i.test(msg.text())) cspErrors.push(msg.text());
  });
  try {
    await page.goto(`${SHORT}/${code}`);
    await page.fill('input[name="password"]', PASSWORD);
    await Promise.all([page.waitForURL(TARGET, { timeout: 10_000 }), page.click('[type="submit"]')]);
    console.log(`  \x1b[32mPASS\x1b[0m ${name}: the password form leads to the original URL`);
  } catch (err) {
    failed++;
    console.log(`  \x1b[31mFAIL\x1b[0m ${name}: the password form leads to the original URL`);
    console.log(`       stayed at ${page.url()}`);
    for (const line of cspErrors.length ? cspErrors : [String(err.message).split('\n')[0]]) {
      console.log(`       ${line}`);
    }
  } finally {
    await browser.close();
  }
}

console.log(`\n${3 - failed} passed, ${failed} failed`);
process.exit(failed ? 1 : 0);
