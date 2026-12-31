import { ask, fill, offeredPasskeys, openConnect, status, usable } from './core.js';

async function badge(tabId, text, color) {
  await chrome.action.setBadgeBackgroundColor({ tabId, color });
  await chrome.action.setBadgeText({ tabId, text });
  setTimeout(() => chrome.action.setBadgeText({ tabId, text: '' }).catch(() => {}), 2500);
}

/** Fills at once when there is no doubt which entry is meant, otherwise lets the user choose. */
export async function fillOrChoose(tab) {
  const answer = await ask({ action: 'list', url: tab.url, passive: true });
  const exact = (answer.items ?? []).filter((item) => item.exact);
  if (answer.ok && exact.length === 1) {
    const result = await fill(tab, exact[0].uuid);
    if (result.ok) return badge(tab.id, '✓', '#1a7f37');
  }
  await chrome.action.openPopup();
}

chrome.commands.onCommand.addListener((command, tab) => {
  if (command === 'fill' && tab?.url) fillOrChoose(tab).catch(() => badge(tab.id, '!', '#b3261e'));
});

/** Whether the menu should open by itself. The page's side only learns yes or no, never the accounts. */
async function peek(sender, { kind }) {
  if (!sender.tab?.url || new URL(sender.tab.url).origin !== sender.origin) return { offer: false };
  const answer = await ask({ action: 'list', url: sender.tab.url, passive: true });
  if (!answer.ok) return { offer: ['locked', 'unapproved'].includes(answer.code) };
  if (kind === 'new' || usable(answer.items, kind === 'code').length > 0) return { offer: true };
  return { offer: kind !== 'code' && (await offeredPasskeys(sender.tab)).length > 0 };
}

// ---- Saving. The app holds the password from here on; the browser only keeps the number of the offer.

const OFFER_MINUTES = 5;
const session = chrome.storage.session;

async function offerSaving(tab, { login, password, fresh }, silent) {
  const { host } = new URL(tab.url);
  const { never = [] } = await chrome.storage.local.get('never');
  if (never.includes(host)) return;
  const offerKey = `offer:${tab.id}`;
  const loginKey = `login:${tab.id}`;
  const stored = await session.get([offerKey, loginKey]);
  const step = stored[loginKey];
  // the account typed on the page before, for a sign-in in two steps
  const account = login || (step?.host === host && Date.now() - step.at < 10 * 60_000 ? step.login : '');
  const answer = await ask({ action: 'check', url: tab.url, login: account, password, passive: true });
  if (!answer.ok) return;
  if (stored[offerKey]) {
    ask({ action: 'forget', offer: stored[offerKey].offer });
    await session.remove(offerKey);
  }
  if (!answer.offer) return;
  const { offer, state, items, title } = answer;
  await session.set({ [offerKey]: { offer, state, items, title, login: answer.login, host, fresh, at: Date.now() } });
  if (!silent) await chrome.tabs.sendMessage(tab.id, { to: 'page', part: 'save', offer: true, fresh }, { frameId: 0 }).catch(() => {});
}

/** The user sent a sign-in form. The app holds it even while the vault is locked. */
async function captured(sender, message) {
  if (!sender.tab?.url || new URL(sender.tab.url).origin !== sender.origin) return {};
  if (message.password) await offerSaving(sender.tab, message);
  else if (message.login) await session.set({ [`login:${sender.tab.id}`]: { login: message.login, host: new URL(sender.tab.url).host, at: Date.now() } });
  return {};
}

/** A generated password was put in a form: held at once, so that it is not lost if the sending is missed. */
async function generated(sender, message) {
  if (sender.origin !== location.origin || !sender.tab) return {};
  await offerSaving(await chrome.tabs.get(sender.tab.id), { ...message, fresh: true }, true);
  return {};
}

/** Asked by each new page of a tab. */
async function pending(sender) {
  if (sender.frameId !== 0) return {};
  const key = `offer:${sender.tab.id}`;
  const { [key]: offer } = await session.get(key);
  if (!offer) return {};
  if (Date.now() - offer.at > OFFER_MINUTES * 60_000) {
    await session.remove(key);
    return {};
  }
  return { offer: true, fresh: offer.fresh };
}

async function rejected(sender) {
  if (sender.frameId !== 0) return {};
  const key = `offer:${sender.tab.id}`;
  const { [key]: offer } = await session.get(key);
  if (offer) {
    await session.remove(key);
    await ask({ action: 'forget', offer: offer.offer });
  }
  return {};
}

// ---- Passkeys. The app asks the user; a locked vault is opened first.

const UNLOCK_SECONDS = 45;
let askingPasskey = false;

const SIGNALS = ['passkey_unknown', 'passkey_accepted', 'passkey_renamed'];

async function passkey(sender, { asked, id, passkey: options, ancestors = [] }) {
  const { tab } = sender;
  if (asked === 'passkey_ready') {
    const { ok, code } = await status();
    return { ok: ok || code === 'locked' };
  }
  if (!['passkey_create', 'passkey_get', 'passkey_conditional', ...SIGNALS].includes(asked) || !tab?.active || !/^https?:/.test(sender.origin)) return { ok: false };
  const top = new URL(tab.url).origin;
  if (sender.frameId === 0 && top !== sender.origin) return { ok: false };
  const embedded = top !== sender.origin || ancestors.some((origin) => origin !== sender.origin);
  if (SIGNALS.includes(asked)) {
    // not waited for, and never unlocks: the page must not learn whether anything came of it
    ask({ action: asked, url: `${sender.origin}/`, passkey: options });
    return { ok: true };
  }
  if (asked === 'passkey_conditional') {
    // the menu is only shown for the site in the address bar
    if (embedded) return { ok: false };
    await session.set({ [`passkey:${tab.id}`]: { id, document: sender.documentId, origin: sender.origin, passkey: options } });
    return { ok: true };
  }
  // names of their own, so that an app from before frames were supported refuses instead of signing as if there were none
  if (embedded) return signWith({ action: asked.replace('passkey_', 'passkey_embedded_'), url: `${sender.origin}/`, top, passkey: options });
  return signWith({ action: asked, url: `${sender.origin}/`, passkey: options });
}

/** The user chose a passkey in the menu. */
async function passkeyChosen(sender, { uuid }) {
  if (sender.origin !== location.origin || !sender.tab) return { ok: false };
  const key = `passkey:${sender.tab.id}`;
  const { [key]: offer } = await session.get(key);
  const tab = await chrome.tabs.get(sender.tab.id);
  if (!offer || new URL(tab.url).origin !== offer.origin) return { ok: false, error: 'Trang không còn chờ passkey, hãy thử lại.' };
  const answer = await signWith({ action: 'passkey_get', url: `${offer.origin}/`, uuid, passkey: offer.passkey });
  if (!answer.ok) return { ok: false, code: answer.code, error: answer.error };
  const taken = await chrome.tabs.sendMessage(tab.id, { to: 'passkey', id: offer.id, result: answer }, { documentId: offer.document }).catch(() => false);
  await session.remove(key);
  return taken ? { ok: true } : { ok: false, error: 'Trang không còn chờ passkey, hãy thử lại.' };
}

async function signWith(request) {
  if (askingPasskey) return { ok: false, code: 'busy', error: 'Đang hỏi về một passkey khác.' };
  askingPasskey = true;
  try {
    let answer = await ask(request);
    if (answer.code !== 'locked') return answer;
    await ask({ action: 'unlock' });
    for (let left = UNLOCK_SECONDS; left > 0 && answer.code === 'locked'; left -= 1) {
      await new Promise((resolve) => setTimeout(resolve, 1000));
      answer = await status();
    }
    return answer.ok ? await ask(request) : answer;
  } finally {
    askingPasskey = false;
  }
}

chrome.tabs.onRemoved.addListener((id) => session.remove([`offer:${id}`, `login:${id}`, `passkey:${id}`]));

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  const handler = { peek, captured, generated, pending, rejected, passkey, passkeyChosen }[message.action];
  if (sender.id !== chrome.runtime.id || message.to !== 'background' || !handler) return;
  handler(sender, message).then(reply, () => reply({ offer: false }));
  return true;
});

/**
 * Tells the app that the extension works. When it was loaded from the app's folder, the app updates the files,
 * so another version there means loading them again. The store updates its own copy.
 */
async function hello() {
  const own = chrome.runtime.getManifest().version;
  const { version } = await ask({ action: 'hello', version: own });
  const { reloadedFor } = await chrome.storage.local.get('reloadedFor');
  if (chrome.runtime.getManifest().update_url) return;
  if (version && version !== own && reloadedFor !== version) {
    await chrome.storage.local.set({ reloadedFor: version });
    chrome.runtime.reload();
  }
}

// each time the browser wakes this script, so connecting it later in the app is noticed too
hello();
chrome.runtime.onInstalled.addListener(async ({ reason }) => {
  if (reason === 'install' && !(await status()).ok) openConnect();
  // pages that are already open get the button without being loaded again
  for (const tab of await chrome.tabs.query({ url: ['https://*/*', 'http://*/*'] })) {
    if (tab.discarded) continue;
    chrome.scripting.executeScript({ target: { tabId: tab.id, allFrames: true }, files: ['fields.js', 'inline.js'] }).catch(() => {});
  }
});

globalThis.companion = { ask, fill, fillOrChoose };
