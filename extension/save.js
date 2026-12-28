import { ask, connect, explain, favicon } from './core.js';
import { watchVisible } from './visible.js';

const $ = (id) => document.getElementById(id);
const main = document.querySelector('main');
const { id } = await chrome.tabs.getCurrent();
const page = (content) => chrome.tabs.sendMessage(id, { to: 'page', part: 'save', ...content }, { frameId: 0 }).catch(() => {});
new ResizeObserver(() => page({ height: Math.ceil(main.getBoundingClientRect().height) })).observe(main);
const visible = watchVisible(main);

const key = `offer:${id}`;
let { [key]: offer } = await chrome.storage.session.get(key);
const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

async function finish(forget) {
  await chrome.storage.session.remove(key);
  if (forget) await ask({ action: 'forget', offer: offer.offer });
  await page({ close: true });
}

function note(text) {
  $('note').textContent = text ?? '';
  $('note').hidden = !text;
}

/** What the main button does next, when it is not saving. */
let help = null;

function problem(answer) {
  const { text, button, run } = explain(answer);
  $('problem').textContent = text;
  $('problem').hidden = false;
  help = button ? run : null;
  if (button) $('save').textContent = button;
  $('save').hidden = answer.code === 'expired';
}

function showTarget() {
  help = null;
  $('problem').hidden = true;
  const updating = $('target').value !== '';
  $('names').hidden = updating;
  $('heading').textContent = updating ? 'Cập nhật mật khẩu?' : 'Lưu tài khoản mới?';
  $('save').textContent = updating ? 'Cập nhật' : 'Lưu';
}

function showOffer() {
  $('target').replaceChildren(
    ...offer.items.map((item) => new Option([item.title, item.login].filter(Boolean).join(' · ') + (item.exact ? '' : ` (${item.host})`), item.uuid)),
    new Option('Tạo mục mới', ''),
  );
  $('target').value = offer.state === 'update' ? offer.items[0].uuid : '';
  $('targets').hidden = !offer.items.length;
  showTarget();
  if (offer.state === 'locked') {
    $('heading').textContent = 'Lưu tài khoản này?';
    $('save').textContent = 'Mở khóa và lưu';
    note('Vault đang khóa. App giữ tạm mật khẩu này tối đa 10 phút.');
  }
}

/** Waits for the vault to open and has the app compare what it holds. */
let waiting = false;
async function opened() {
  waiting = true;
  try {
    let refused = 0;
    for (;;) {
      const answer = await ask({ action: 'recheck', offer: offer.offer, login: $('login').value });
      // right after opening, the app is still reading which browsers are allowed
      const early = answer.code === 'unapproved' && ++refused < 4;
      if (!early && !['locked', 'not_running'].includes(answer.code)) return answer;
      await sleep(1000);
    }
  } finally {
    waiting = false;
  }
}

async function save() {
  $('save').disabled = true;
  const answer = await ask({ action: 'save', offer: offer.offer, uuid: $('target').value || undefined, title: $('title').value, login: $('login').value });
  $('save').disabled = false;
  if (answer.ok) return finish(false);
  problem(answer);
}

/** The user wanted it saved before the vault was open: done at once, unless there is something to choose. */
async function saveWhenOpen() {
  if (waiting) return;
  note('Đang chờ mở khóa vault…');
  const answer = await opened();
  if (!answer.ok) {
    note();
    return problem(answer);
  }
  if (!answer.offer) {
    $('heading').textContent = 'Mật khẩu này đã có trong vault';
    $('form').hidden = true;
    await sleep(1800);
    return finish(false);
  }
  offer = { ...offer, state: answer.state, items: answer.items, login: answer.login, wanted: false };
  await chrome.storage.session.set({ [key]: offer });
  note();
  showOffer();
  const named = offer.items.filter((item) => item.exact && item.login?.toLowerCase() === offer.login?.toLowerCase());
  const clear = offer.login && (offer.items.length === 0 || (offer.state === 'update' && named.length === 1));
  if (clear) await save(); else note('Vault đã mở. Chọn nơi lưu.');
}

if (!offer) {
  await page({ close: true });
} else {
  $('icon').src = favicon(offer.host);
  $('site').textContent = offer.host;
  $('title').value = offer.title;
  $('login').value = offer.login;
  $('target').addEventListener('change', showTarget);
  showOffer();

  $('form').addEventListener('submit', async (event) => {
    event.preventDefault();
    if (!event.isTrusted || !visible(250) || $('save').disabled) return;
    if (offer.state === 'locked') {
      if (help === 'connect' && !await connect()) return;
      $('problem').hidden = true;
      // kept, so that a page loaded in the meantime goes on with it
      offer = { ...offer, wanted: true };
      await chrome.storage.session.set({ [key]: offer });
      await ask({ action: 'unlock' });
      return saveWhenOpen();
    }
    if (help === 'open') {
      // locked again since: the choice made here stays
      if (waiting) return;
      await ask({ action: 'unlock' });
      const answer = await opened();
      if (!answer.ok) return problem(answer);
      if (!answer.offer) return finish(false);
    } else if (help === 'connect') {
      if (!await connect()) return;
    }
    await save();
  });
  $('later').addEventListener('click', (event) => { if (event.isTrusted) finish(true); });
  $('never').addEventListener('click', async (event) => {
    if (!event.isTrusted || !visible(250)) return;
    const { never = [] } = await chrome.storage.local.get('never');
    await chrome.storage.local.set({ never: [...new Set([...never, offer.host])] });
    await finish(true);
  });
  if (offer.wanted) await saveWhenOpen();
}
