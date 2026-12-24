// Signs a browser of its own in to app.loopable.ai as one of the Playground's
// test profiles, for the verifier (agents/verifier.md, "Signing in to the
// Playground"). The password is read from the profiles file and typed by this
// process, so it never enters an agent's context.
//
//   import { signIn } from '<plugin>/scripts/playground-signin.mjs';
//   const { browser, page, me } = await signIn(chromium, 'pm'); // Playwright's chromium
//   ...check the criterion on `page`...
//   await browser.close();
//
// Nothing here prints, logs or saves the password, takes a screenshot, or
// records a trace, a video or a HAR. Every error is one of this file's own
// sentences: Playwright's errors quote what was typed, so none is passed on.
import { readFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';

export const APP = 'https://app.loopable.ai';
export const AUTH_HOST = 'auth.loopable.ai';
export const STUDIO = 'Playground';
export const ROLES = ['admin', 'pm', 'developer', 'client'];
export const NO_FILE = 'no Playground profiles file is on this machine';

export class SignInStop extends Error {}
const stop = (why) => new SignInStop(why);

function profileFor(role, file) {
  let text;
  try {
    text = readFileSync(file, 'utf8');
  } catch (e) {
    throw stop(e.code === 'ENOENT' ? NO_FILE : 'the Playground profiles file could not be read');
  }
  let p;
  try {
    p = JSON.parse(text).profiles[role];
  } catch {
    // A parse error quotes the text it could not read.
    throw stop('the Playground profiles file is not the JSON it should be');
  }
  if (!p || typeof p.email !== 'string' || !p.email || typeof p.password !== 'string' || !p.password) {
    throw stop(`the Playground profiles file has no complete ${role} profile`);
  }
  return p;
}

/**
 * Why this account, as GET /v1/me answers it, is not a Playground-only one, or
 * null when it is. A client seat's `name` is the client organization; its
 * studio is `studio_name`. No other studio's name is repeated back.
 */
export function outsidePlayground(me) {
  if (!me || !Array.isArray(me.memberships) || !Array.isArray(me.projects)) {
    return 'the app did not say which studios this profile has';
  }
  if (me.role === 'admin') return 'the profile is a Loopable admin, who sees every studio';
  if (me.memberships.length === 0) return 'the profile has no seat in any studio';
  const studios = new Set();
  for (const m of me.memberships) {
    if ((m.kind === 'client' ? m.studio_name : m.name) !== STUDIO) return 'the profile shows another studio';
    studios.add(m.studio_id);
  }
  if (studios.size !== 1) return 'the profile shows another studio';
  if (me.projects.some((p) => !studios.has(p.studio_id))) return "the profile shows another studio's project";
  return null;
}

const at = (url) => {
  try {
    return new URL(url);
  } catch {
    return null;
  }
};
const onSignInPage = (url) => at(url)?.protocol === 'https:' && at(url).hostname === AUTH_HOST;

/**
 * A new browser from `chromium`, signed in as `role` and shown to hold the
 * Playground studio and nothing else. Close it when the check ends. It throws a
 * SignInStop, and leaves no browser open, when anything is not as expected.
 */
export async function signIn(chromium, role, { launch, file, env = process.env, timeout = 45000 } = {}) {
  if (!ROLES.includes(role)) throw stop(`no such role: the profiles are ${ROLES.join(', ')}`);
  if (/pw:|\*/.test(env.DEBUG ?? '') || env.PWDEBUG || env.DEBUG_FILE) {
    throw stop('unset DEBUG and PWDEBUG first: Playwright logs what it types');
  }
  const profile = profileFor(role, file ?? join(homedir(), '.config', 'loopable', 'playground-profiles.json'));

  let browser;
  let step = 'starting a browser';
  try {
    browser = await chromium.launch(launch);
    const page = await (await browser.newContext()).newPage();
    page.setDefaultTimeout(timeout);

    step = 'opening the sign-in page';
    await page.goto(APP);
    await page.waitForURL((u) => onSignInPage(String(u)));
    const password = page.locator('input[name="password"]:visible');
    await password.waitFor();
    // Asked again at the moment of typing: the page may have moved on.
    if (!onSignInPage(page.url())) throw stop("this is not the app's own sign-in page");
    await page.locator('input[name="username"]:visible').fill(profile.email);
    await password.fill(profile.password);

    step = 'signing in (the page refused the profile, or asked for more than address and password)';
    const [answer] = await Promise.all([
      page.waitForResponse((r) => r.request().method() === 'GET' && at(r.url())?.pathname === '/v1/me'),
      page.locator('button[type="submit"]:visible').click(),
    ]);

    step = "reading the profile's studios";
    if (at(page.url())?.origin !== APP || !answer.ok()) throw stop('the sign-in did not land in the app');
    const me = await answer.json();
    const why = outsidePlayground(me);
    if (why) throw stop(`stopped: ${why}`);
    return { browser, page, me };
  } catch (e) {
    await browser?.close().catch(() => {});
    throw e instanceof SignInStop ? e : stop(`failed while ${step}`);
  }
}
