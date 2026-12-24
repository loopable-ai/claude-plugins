// Tests for playground-signin.mjs with a stand-in for Playwright's chromium:
// no browser, no network, a made-up profiles file. Prints one `name<TAB>ok|no`
// line per case, which plugin/hooks/test.sh counts.
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { signIn, NO_FILE } from './playground-signin.mjs';

const SECRET = 'made-up-Passw0rd!';
const SIGN_IN = 'https://auth.loopable.ai/login';
const dir = mkdtempSync(join(tmpdir(), 'pg-signin-'));
const file = join(dir, 'playground-profiles.json');
const profiles = (p) => JSON.stringify({ app: 'https://app.loopable.ai', studio: 'Playground', profiles: p });
writeFileSync(file, profiles({ pm: { email: 'pm@example.test', password: SECRET } }));

const studio = (name, id = 's1') => ({ kind: 'studio', name, studio_id: id });
const client = (studioName, id = 's1') => ({ kind: 'client', name: 'Acme', studio_name: studioName, studio_id: id });
const seat = (memberships, projects = [{ studio_id: 's1' }], role = 'member') => ({ role, memberships, projects });

// One fake browser: what was typed, whether it was closed, how many it opened.
function fake({ me = seat([studio('Playground')]), opens = SIGN_IN, atTyping, lands = 'https://app.loopable.ai/', fillError, first, ok = true } = {}) {
  const seen = { typed: [], closed: 0, launched: 0, shots: 0 };
  let url = 'about:blank';
  const page = {
    setDefaultTimeout() {},
    url: () => url,
    async goto() { url = opens; },
    async waitForURL(pred) { if (!pred(new URL(url))) throw new Error('timeout'); },
    screenshot: async () => { seen.shots += 1; },
    locator: (sel) => ({
      async waitFor() { if (atTyping) url = atTyping; },
      async fill(value) {
        // Playwright's own errors quote the value being typed.
        if (fillError && sel.includes('password')) throw new Error(`locator.fill: fill("${value}") timed out`);
        seen.typed.push(value);
      },
      async click() { url = lands; },
    }),
    async waitForResponse(pred) {
      const answer = (method, path, json) => ({ url: () => `https://api.loopable.ai${path}`, request: () => ({ method: () => method }), ok: () => ok, json });
      // `first` is another response the page gets before the answer.
      const other = first && answer(...first, async () => { throw new Error('not the answer'); });
      const r = [other, answer('GET', '/v1/me', async () => me)].find((x) => x && pred(x));
      if (!r) throw new Error('timeout');
      return r;
    },
  };
  const chromium = {
    async launch() {
      seen.launched += 1;
      return { newContext: async () => ({ newPage: async () => page }), close: async () => { seen.closed += 1; } };
    },
  };
  return { chromium, seen };
}

let printed = '';
for (const out of ['log', 'error', 'warn', 'info', 'debug']) console[out] = (...a) => { printed += a.join(' '); };
const say = (name, ok) => process.stdout.write(`${name}\t${ok ? 'ok' : 'no'}\n`);

async function run(setup = {}, { role = 'pm', ...opts } = {}) {
  const { chromium, seen } = fake(setup);
  try {
    const session = await signIn(chromium, role, { file, env: {}, ...opts });
    return { seen, session, message: '' };
  } catch (e) {
    return { seen, message: e.message, error: e };
  }
}
// Refused, its browser closed, and no password in what it says.
const stopped = (r, words) =>
  !r.session && r.message.includes(words) && r.seen.closed === r.seen.launched && !`${r.message}${r.error.stack}`.includes(SECRET) && !r.error.cause;

let r = await run();
say('signs in with the role\'s profile and leaves the browser open', r.session?.me.memberships.length === 1 && r.seen.closed === 0 && r.seen.typed.join() === `pm@example.test,${SECRET}`);
say('takes no screenshot', r.seen.shots === 0);
r = await run({ me: seat([client('Playground')]) });
say('a client seat in the Playground is let through', Boolean(r.session));

r = await run({}, { file: join(dir, 'absent.json') });
say('without the file it says so and opens no browser', r.message === NO_FILE && r.seen.launched === 0);
r = await run({}, { role: 'admin' });
say('a role the file does not hold is refused', stopped(r, 'no complete admin profile') && r.seen.launched === 0);
r = await run({}, { role: 'owner' });
say('a role that is not one of the four is refused', stopped(r, 'no such role'));
const broken = join(dir, 'broken.json');
writeFileSync(broken, `{"profiles": {"pm": {"password": "${SECRET}" oops`);
r = await run({}, { file: broken });
say('a broken file is refused without quoting it', stopped(r, 'not the JSON it should be'));
r = await run({}, { env: { DEBUG: 'pw:api' } });
say('Playwright debug logging is refused', stopped(r, 'unset DEBUG') && r.seen.launched === 0);

r = await run({ opens: 'https://login.example.test/login' });
say('types nothing when the app leads somewhere else', stopped(r, 'opening the sign-in page') && r.seen.typed.length === 0);
r = await run({ atTyping: 'https://login.example.test/login' });
say('types nothing when the page moved on before typing', stopped(r, "not the app's own sign-in page") && r.seen.typed.length === 0);
r = await run({ fillError: true });
say('an error from the browser is never passed on', stopped(r, 'failed while'));
r = await run({ lands: 'https://auth.loopable.ai/newpassword' });
say('a page that asks for more stops it', stopped(r, 'did not land in the app'));

r = await run({ opens: 'http://auth.loopable.ai/login' });
say('types nothing on a plain-http sign-in page', stopped(r, 'opening the sign-in page') && r.seen.typed.length === 0);
r = await run({}, { env: { PWDEBUG: '1' } });
say('PWDEBUG is refused', stopped(r, 'unset DEBUG') && r.seen.launched === 0);
r = await run({}, { env: { DEBUG_FILE: join(dir, 'debug.log') } });
say('DEBUG_FILE is refused', stopped(r, 'unset DEBUG') && r.seen.launched === 0);
const partial = join(dir, 'partial.json');
writeFileSync(partial, profiles({ pm: { password: SECRET }, developer: { email: 'developer@example.test' } }));
r = await run({}, { file: partial });
say('a profile with no address is refused', stopped(r, 'no complete pm profile') && r.seen.launched === 0);
r = await run({}, { file: partial, role: 'developer' });
say('a profile with no password is refused', stopped(r, 'no complete developer profile') && r.seen.launched === 0);
r = await run({}, { file: dir });
say('a file that cannot be read is said to be so', stopped(r, 'could not be read') && r.seen.launched === 0);
r = await run({ first: ['OPTIONS', '/v1/me'] });
say('a preflight is not taken for the answer', Boolean(r.session));
r = await run({ first: ['GET', '/v1/config'] });
say('another call is not taken for the answer', Boolean(r.session));
r = await run({ ok: false });
say('an answer that is not ok stops it', stopped(r, 'did not land in the app'));
r = await run({ me: { role: 'member', memberships: [studio('Playground')] } });
say('an answer with no project list stops it', stopped(r, 'did not say which studios'));

r = await run({ me: seat([studio('Playground'), studio('Other Studio', 's2')]) });
say('another studio stops it, unnamed', stopped(r, 'shows another studio') && !r.message.includes('Other Studio'));
r = await run({ me: seat([client('Other Studio')]) });
say('a client seat of another studio stops it', stopped(r, 'shows another studio'));
r = await run({ me: seat([studio('Playground'), studio('Playground', 's2')]) });
say('a second studio with the same name stops it', stopped(r, 'shows another studio'));
r = await run({ me: seat([studio('Playground')], [{ studio_id: 's2' }]) });
say("another studio's project stops it", stopped(r, "another studio's project"));
r = await run({ me: seat([studio('Playground')], [], 'admin') });
say('a Loopable admin account stops it', stopped(r, 'Loopable admin'));
r = await run({ me: seat([]) });
say('an account with no seat stops it', stopped(r, 'no seat'));
r = await run({ me: {} });
say('an answer that names no studios stops it', stopped(r, 'did not say which studios'));

say('prints nothing', printed === '');
rmSync(dir, { recursive: true, force: true });
