import { ask, connect, explain, fill, itemRow, linkText, offeredPasskeys, searcher, setNew, usable } from './core.js';
import { watchVisible } from './visible.js';

const list = document.getElementById('items');
const message = document.getElementById('message');
const action = document.getElementById('action');
const state = document.getElementById('state');
const keys = document.getElementById('keys');
const search = document.getElementById('search');
const code = location.hash === '#code';
const fresh = location.hash === '#new';

const { id } = await chrome.tabs.getCurrent();
const page = (content) => chrome.tabs.sendMessage(id, { to: 'page', ...content }).catch(() => {});
new ResizeObserver(() => page({ height: Math.ceil(document.querySelector('main').getBoundingClientRect().height) }))
  .observe(document.querySelector('main'));

const visible = watchVisible(document.querySelector('main'));
const trusted = (event) => event.isTrusted && visible(250);

let selected = -1;
let waiting = null;
/** The entries of this page, shown again when the search is cleared. */
let own = [];
let passkeys = [];

function select(index) {
  const rows = [...list.children];
  if (!rows.length) return;
  selected = (index + rows.length) % rows.length;
  rows.forEach((row, at) => row.setAttribute('aria-selected', String(at === selected)));
  rows[selected].scrollIntoView({ block: 'nearest' });
}

async function choose(item, agreed) {
  const tab = await chrome.tabs.get(id);
  if (item.other && !agreed) {
    state.hidden = false;
    keys.hidden = true;
    list.replaceChildren();
    message.textContent = linkText(item, tab.url);
    action.hidden = false;
    action.textContent = 'Điền và nhớ trang này';
    action.onclick = (event) => { if (trusted(event)) choose(item, tab.url); };
    action.focus();
    return;
  }
  // agreed to one address: the tab may have gone elsewhere since
  if (agreed && new URL(agreed).origin !== new URL(tab.url).origin) return report({ error: 'Trang đã đổi, hãy chọn lại.' });
  const result = await fill(tab, item.uuid, agreed ? true : undefined);
  if (result.ok) page({ close: true }); else report(result);
}

function report(answer) {
  const { text, button, run } = explain(answer);
  list.replaceChildren();
  state.hidden = false;
  keys.hidden = true;
  message.textContent = text;
  action.hidden = !button;
  action.textContent = button ?? '';
  action.onclick = async (event) => {
    if (!trusted(event)) return;
    if (run === 'connect') return await connect() ? load() : undefined;
    const next = await ask({ action: 'open' });
    if (!next.ok) report(next);
  };
}

function row(item) {
  const entry = itemRow(item);
  entry.addEventListener('mousemove', () => select([...list.children].indexOf(entry)));
  entry.addEventListener('click', (event) => { if (trusted(event)) choose(item); });
  entry.addEventListener('chosen', () => choose(item));
  return entry;
}

function passkeyRow(passkey) {
  const { title, user, host, created } = passkey;
  // two for one account look the same but for their age
  const twice = passkeys.filter((other) => other.user === user && other.title === title).length > 1;
  const entry = itemRow({ title: user || title, host, exact: true,
    login: ['Passkey', user ? title : '', twice && created ? `tạo ${new Date(created * 1000).toLocaleDateString('vi')}` : ''].filter(Boolean).join(' · ') });
  const use = async () => {
    list.replaceChildren();
    state.hidden = false;
    keys.hidden = true;
    action.hidden = true;
    message.textContent = 'Xác nhận trong Enpass Companion…';
    const result = await chrome.runtime.sendMessage({ to: 'background', action: 'passkeyChosen', uuid: passkey.uuid });
    if (result?.ok) return page({ close: true });
    if (result?.code === 'cancelled' || result?.code === 'elsewhere') return showOwn();
    report(result ?? {});
  };
  entry.addEventListener('mousemove', () => select([...list.children].indexOf(entry)));
  entry.addEventListener('click', (event) => { if (trusted(event)) use(); });
  entry.addEventListener('chosen', use);
  return entry;
}

/** A strong password for a form that asks for a new one. */
async function suggest() {
  const { ok, password } = await ask({ action: 'generate' });
  if (!ok || !password) return report({ code: 'failed' });
  const entry = document.createElement('li');
  entry.className = 'item strong';
  entry.role = 'option';
  const line = (name, text) => Object.assign(document.createElement('span'), { className: name, textContent: text });
  const tile = Object.assign(document.createElement('img'), { className: 'tile', src: 'icon128.png', alt: '' });
  entry.append(tile, line('title', 'Dùng mật khẩu mạnh'), line('login', password));
  const use = async () => {
    const done = await setNew(await chrome.tabs.get(id), password);
    if (!done) return report({ error: 'Không điền được vào ô này.' });
    await chrome.runtime.sendMessage({ to: 'background', action: 'generated', login: done.login, password }).catch(() => {});
    page({ close: true });
  };
  entry.addEventListener('mousemove', () => select(0));
  entry.addEventListener('click', (event) => { if (trusted(event)) use(); });
  entry.addEventListener('chosen', use);
  state.hidden = true;
  keys.hidden = false;
  selected = -1;
  list.replaceChildren(entry);
}

function show(answer) {
  clearTimeout(waiting);
  if (!answer.ok) {
    report(answer);
    // carries on by itself once the vault is open
    if (answer.code === 'locked' || answer.code === 'not_running') waiting = setTimeout(load, 1500);
    return;
  }
  if (fresh) return suggest();
  own = usable(answer.items, code);
  search.hidden = false;
  showOwn();
}

function showOwn() {
  if (own.length || passkeys.length) showRows(own, passkeys); else report({ code: 'nothing' });
}

function showRows(items, first = []) {
  state.hidden = true;
  keys.hidden = false;
  selected = -1;
  list.replaceChildren(...first.map(passkeyRow), ...items.map(row));
}

function showFound(answer) {
  if (!answer) return showOwn();
  if (!answer.ok) return report(answer);
  const items = usable(answer.items, code);
  if (!items.length) return report({ error: 'Không tìm thấy mục nào.' });
  showRows(items);
  select(0);
}

const find = searcher((await chrome.tabs.get(id)).url, showFound);
search.addEventListener('input', () => find(search.value));
search.addEventListener('keydown', (event) => {
  if (event.isComposing || !event.isTrusted) return;
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault();
    select(selected + (event.key === 'ArrowDown' ? 1 : -1));
  } else if (event.key === 'Enter') {
    event.preventDefault(); // or it would press the button this may bring up
    if (selected >= 0 && visible(250)) list.children[selected]?.dispatchEvent(new CustomEvent('chosen'));
  }
});
document.addEventListener('keydown', (event) => {
  if (event.key === 'Escape' && !event.isComposing) page({ close: true, back: true });
});

async function load() {
  const tab = await chrome.tabs.get(id);
  const answer = await ask({ action: 'list', url: tab.url, passive: true });
  passkeys = answer.ok && !code && !fresh ? await offeredPasskeys(tab) : [];
  show(answer);
}

// the page may ask for a passkey only after the menu was opened
chrome.storage.session.onChanged.addListener((changes) => {
  if (changes[`passkey:${id}`]?.newValue && !search.value && !search.hidden) load();
});

// the arrows and Return stay with the field, which keeps the focus
chrome.runtime.onMessage.addListener((request, sender) => {
  if (sender.id !== chrome.runtime.id || sender.tab?.id !== id || request.to !== 'menu') return;
  if (request.key === 'ArrowDown') select(selected + 1);
  if (request.key === 'ArrowUp') select(selected < 0 ? -1 : selected - 1);
  if (request.key === 'Enter' && selected >= 0 && visible(0)) list.children[selected].dispatchEvent(new CustomEvent('chosen'));
});

await load();
