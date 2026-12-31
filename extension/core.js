const HOST = 'com.github.leolionart.enpass_companion';

/** Asks the app. Never throws: a missing app is an answer too. */
export async function ask(message) {
  try {
    return await chrome.runtime.sendNativeMessage(HOST, message);
  } catch (error) {
    return { ok: false, code: 'disconnected', error: String(error.message ?? error) };
  }
}

/** Whether this browser may ask for accounts. Matches nothing, and never brings anything up in the app. */
export function status() {
  return ask({ action: 'list', url: 'https://connect.invalid/', passive: true });
}

const CONNECT = chrome.runtime.getURL('connect.html');

async function connectTab() {
  const [open] = await chrome.runtime.getContexts({ contextTypes: ['TAB'], documentUrls: [CONNECT] });
  return open;
}

/** The page that leads from a missing app to a connected one. */
export async function openConnect() {
  const open = await connectTab();
  if (open) {
    await chrome.tabs.update(open.tabId, { active: true });
    await chrome.windows.update(open.windowId, { focused: true });
  } else {
    await chrome.windows.create({ url: CONNECT, type: 'popup', width: 460, height: 440 });
  }
}

/** Opens that page and waits: true once connected, false when the user closed it. */
export async function connect() {
  await openConnect();
  for (;;) {
    await new Promise((resolve) => setTimeout(resolve, 1000));
    if ((await status()).ok) return true;
    if (!await connectTab()) return false;
  }
}

/** For these the connect page is the way on. */
export const needsConnecting = (answer) => ['disconnected', 'unapproved'].includes(answer.code);

export async function activeTab() {
  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  return tab;
}

async function inject(tab, values) {
  const target = { tabId: tab.id, allFrames: true };
  // a tab from before the extension was loaded does not have it yet
  await chrome.scripting.executeScript({ target, files: ['fields.js'] });
  const results = await chrome.scripting.executeScript({
    target,
    func: (origin, given) => globalThis.enpassCompanion.signIn(origin, given),
    args: [new URL(tab.url).origin, values],
  });
  return results.map((entry) => entry.result).filter(Boolean);
}

/** Fetches only what the page has room for, then fills it. `link` adds the page to an entry of another site first. */
export async function fill(tab, uuid, link) {
  let frames;
  try {
    frames = await inject(tab, null);
  } catch {
    return { ok: false, error: 'Chrome không cho điền vào trang này.' };
  }
  const fields = [...new Set(frames.flatMap((frame) => frame.needs))];
  if (!fields.length) return { ok: false, error: 'Không thấy ô đăng nhập nào trên trang này.' };

  const answer = await ask({ action: 'fill', url: tab.url, uuid, fields, link });
  if (!answer.ok) return answer;
  const { login, password, totp } = answer;
  const done = await inject(tab, { login: login ?? '', password: password ?? '', totp: totp ?? '' });
  const filled = [...new Set(done.flatMap((frame) => frame.filled))];
  return filled.length ? { ok: true, filled } : { ok: false, error: 'Mục này không có thông tin mà trang đang hỏi.' };
}

/** Puts a new password in the form the menu was opened for. */
export async function setNew(tab, password) {
  try {
    const results = await chrome.scripting.executeScript({
      target: { tabId: tab.id, allFrames: true },
      func: (origin, value) => globalThis.enpassCompanion?.setNew(origin, value),
      args: [new URL(tab.url).origin, password],
    });
    return results.map((entry) => entry.result).find(Boolean) ?? null;
  } catch {
    return null;
  }
}

/** For a one-time code only entries that have one are of use. */
export function usable(items, code) {
  return (items ?? []).filter((item) => !code || item.code);
}

/** The passkeys for a page that waits for one to be chosen under its sign-in field. */
export async function offeredPasskeys(tab) {
  const key = `passkey:${tab.id}`;
  const { [key]: offer } = await chrome.storage.session.get(key);
  if (!offer || new URL(tab.url).origin !== offer.origin) return [];
  // the page may have gone on, or taken the request back
  const waits = await chrome.tabs.sendMessage(tab.id, { to: 'passkey', id: offer.id }, { documentId: offer.document }).catch(() => false);
  if (!waits) return [];
  const answer = await ask({ action: 'passkey_list', url: `${offer.origin}/`, passive: true, passkey: offer.passkey });
  return answer.passkeys ?? [];
}

/** What to tell the user, and the button that helps: `run` is the request it sends. */
export function explain(answer) {
  switch (answer.code) {
    case 'disconnected': return { text: 'Chưa nối được với app Enpass Companion.', button: 'Kết nối…', run: 'connect' };
    case 'not_running': return { text: 'Enpass Companion chưa chạy.', button: 'Mở app', run: 'open' };
    case 'locked': return { text: 'Vault đang khóa.', button: 'Mở khóa', run: 'open' };
    case 'unapproved': return { text: 'Trình duyệt này chưa kết nối với Enpass Companion.', button: 'Kết nối…', run: 'connect' };
    case 'nothing': return { text: 'Không có mục nào lưu cho trang này. Hãy tìm trong vault ở ô phía trên.', button: 'Mở Enpass Companion', run: 'open' };
    default: return { text: answer.error ?? 'Có lỗi không rõ.' };
  }
}

/** Asked before an entry of another site is filled: the user should look at the address once. */
export function linkText(item, url) {
  const { protocol, host } = new URL(url);
  return `Điền “${item.title}” vào ${host}? Trang này sẽ được thêm vào mục đó, lần sau tự hiện.${
    protocol === 'https:' ? '' : ' Chú ý: trang này không dùng kết nối bảo mật (HTTPS).'}`;
}

/** Runs only the last of several quick searches. */
export function searcher(url, show) {
  let turn = 0;
  let waiting = null;
  return (query) => {
    const mine = ++turn;
    clearTimeout(waiting);
    if (!query.trim()) return show(null);
    waiting = setTimeout(async () => {
      const answer = await ask({ action: 'search', url, query });
      if (mine === turn) show(answer);
    }, 120);
  };
}

/** The icon the browser already has for a site. */
export function favicon(host) {
  const url = new URL(chrome.runtime.getURL('/_favicon/'));
  url.searchParams.set('pageUrl', `https://${host}/`);
  url.searchParams.set('size', '32');
  return url.href;
}

export function itemRow(item) {
  const row = document.createElement('li');
  row.className = 'item';
  row.role = 'option';
  const image = document.createElement('img');
  image.className = 'tile';
  image.src = favicon(item.host);
  image.alt = '';
  const line = (name, text) => {
    const span = document.createElement('span');
    span.className = name;
    span.textContent = text;
    return span;
  };
  // the host is shown when the entry was saved for another part of the site
  row.append(image, line('title', item.title),
    line('login', [item.login, item.exact ? '' : item.host].filter(Boolean).join(' · ') || 'Không có tài khoản'));
  return row;
}
