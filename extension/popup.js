import { activeTab, ask, explain, favicon, fill, itemRow, linkText, needsConnecting, openConnect, searcher, status } from './core.js';

const $ = (id) => document.getElementById(id);
const list = $('items');
const search = $('search');
let tab = null;
let items = [];
let shown = [];
let selected = 0;
let find = () => {};

function make(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}

function report(answer) {
  const { text, button, run } = explain(answer);
  $('content').hidden = true;
  $('state').hidden = false;
  $('message').textContent = text;
  $('action').hidden = !button;
  $('action').textContent = button ?? '';
  $('action').onclick = async () => {
    if (run === 'connect') await openConnect(); else await ask({ action: 'open' });
    window.close();
  };
}

function select(index) {
  if (!shown.length) return;
  selected = (index + shown.length) % shown.length;
  [...list.children].forEach((row, at) => row.setAttribute('aria-selected', String(at === selected)));
  list.children[selected].scrollIntoView({ block: 'nearest' });
  showDetail(shown[selected]);
}

function showDetail(item, problem) {
  const top = make('div', 'top');
  const icon = make('img', 'tile');
  icon.src = favicon(item.host);
  icon.alt = '';
  const names = make('div');
  names.append(make('strong', '', item.title), make('small', '', item.host));
  const button = make('button', 'primary', item.other ? 'Điền và nhớ' : 'Điền');
  button.addEventListener('click', () => use(item));
  top.append(icon, names, button);

  const fields = make('div', 'fields');
  const field = (name, label, text) => {
    const row = make('button', 'field');
    const value = make('span');
    value.append(make('small', '', label), text);
    const hint = make('em', '', 'Sao chép');
    row.append(value, hint);
    // the app copies it, so the value never comes here and the clipboard is cleared as usual
    row.addEventListener('click', async () => {
      const answer = await ask({ action: 'copy', url: tab.url, uuid: item.uuid, fields: [name] });
      if (!answer.ok) return showDetail(item, explain(answer).text);
      hint.textContent = 'Đã chép';
      hint.className = 'done';
    });
    fields.append(row);
  };
  if (item.other) return $('detail').replaceChildren(top, make('p', 'login', linkText(item, tab.url)), ...(problem ? [make('p', 'problem', problem)] : []));
  if (item.login) field('login', 'Tài khoản', item.login);
  if (item.password) field('password', 'Mật khẩu', '••••••••••');
  if (item.code) field('totp', 'Mã OTP', '••• •••');
  $('detail').replaceChildren(top, fields, ...(problem ? [make('p', 'problem', problem)] : []));
}

async function use(item) {
  const result = await fill(tab, item.uuid, item.other);
  if (result.ok) window.close(); else showDetail(item, explain(result).text);
}

/** The entries of this page, or what a search found in the whole vault. */
function show(answer) {
  if (answer && !answer.ok) return report(answer);
  shown = answer ? answer.items : items;
  if (!answer && !items.length) return report({ code: 'nothing' });
  $('state').hidden = true;
  $('content').hidden = false;
  $('site').textContent = answer ? 'Kết quả trong vault' : `Gợi ý cho ${new URL(tab.url).hostname}`;
  list.replaceChildren(...shown.map((item, index) => {
    const row = itemRow(item);
    row.addEventListener('click', () => select(index));
    row.addEventListener('dblclick', () => { if (!item.other) use(item); });
    return row;
  }));
  if (shown.length) select(0); else $('detail').replaceChildren(make('p', 'login', 'Không có tài khoản nào khớp.'));
}

async function load() {
  tab = await activeTab();
  const site = /^https?:/.test(tab?.url ?? '');
  const answer = site ? await ask({ action: 'list', url: tab.url, passive: true }) : await status();
  if (needsConnecting(answer)) {
    await openConnect();
    return window.close();
  }
  if (!answer.ok) return report(answer);
  if (!site) return report({ error: 'Trang này không điền được.' });
  items = answer.items ?? [];
  find = searcher(tab.url, show);
  show(null);
  search.focus();
}

search.addEventListener('input', () => find(search.value));
search.addEventListener('keydown', (event) => {
  if (event.isComposing) return;
  if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
    event.preventDefault();
    select(selected + (event.key === 'ArrowDown' ? 1 : -1));
  } else if (event.key === 'Enter' && shown[selected] && !$('content').hidden) {
    event.preventDefault();
    // an entry of another site is filled with the button, next to the address it goes to
    const button = $('detail').querySelector('.primary');
    if (shown[selected].other) button?.focus(); else use(shown[selected]);
  }
});
$('app').addEventListener('click', async () => {
  await ask({ action: 'open' });
  window.close();
});

// The browser gives the setting back by itself when the extension is turned off or removed.
const saving = chrome.privacy.services.passwordSavingEnabled;
const preferred = $('default');

async function showPreferred() {
  const { value, levelOfControl } = await saving.get({});
  const ours = levelOfControl === 'controlled_by_this_extension';
  preferred.checked = ours && !value;
  preferred.disabled = !ours && levelOfControl !== 'controllable_by_this_extension';
  $('note').textContent = preferred.disabled ? 'Một extension khác hoặc quản trị viên đang giữ cài đặt này.'
    : preferred.checked ? 'Enpass Companion hỏi lưu thay cho trình duyệt.'
      : 'Trình duyệt sẽ thôi hỏi lưu, chỉ còn Enpass Companion hỏi.';
}

preferred.addEventListener('change', async () => {
  if (preferred.checked) await saving.set({ value: false }); else await saving.clear({});
  await showPreferred();
});

/** Undoes "never for this site". */
async function showMuted() {
  const site = await activeTab();
  if (!site?.url) return;
  const { host } = new URL(site.url);
  const { never = [] } = await chrome.storage.local.get('never');
  $('muted').hidden = !never.includes(host);
  $('unmute').onclick = async () => {
    await chrome.storage.local.set({ never: never.filter((other) => other !== host) });
    $('muted').hidden = true;
  };
}

showPreferred();
showMuted();
await load();
