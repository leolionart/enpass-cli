import { ask, fill, openConnect, status, usable } from './core.js';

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
  return { offer: answer.ok ? kind === 'new' || usable(answer.items, kind === 'code').length > 0 : ['locked', 'unapproved'].includes(answer.code) };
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

async function passkey(sender, { asked, passkey: options }) {
  const { tab } = sender;
  if (!['passkey_create', 'passkey_get'].includes(asked) || sender.frameId !== 0 || !tab?.active || new URL(tab.url).origin !== sender.origin) return { ok: false };
  if (askingPasskey) return { ok: false, code: 'busy' };
  askingPasskey = true;
  try {
    const request = { action: asked, url: `${sender.origin}/`, passkey: options };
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

chrome.tabs.onRemoved.addListener((id) => session.remove([`offer:${id}`, `login:${id}`]));

chrome.runtime.onMessage.addListener((message, sender, reply) => {
  const handler = { peek, captured, generated, pending, rejected, passkey }[message.action];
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
