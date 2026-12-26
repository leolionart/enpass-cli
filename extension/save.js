import { ask, explain, favicon } from './core.js';
import { watchVisible } from './visible.js';

const $ = (id) => document.getElementById(id);
const main = document.querySelector('main');
const { id } = await chrome.tabs.getCurrent();
const page = (content) => chrome.tabs.sendMessage(id, { to: 'page', part: 'save', ...content }, { frameId: 0 }).catch(() => {});
new ResizeObserver(() => page({ height: Math.ceil(main.getBoundingClientRect().height) })).observe(main);
const visible = watchVisible(main);

const key = `offer:${id}`;
const { [key]: offer } = await chrome.storage.session.get(key);

async function finish(forget) {
  await chrome.storage.session.remove(key);
  if (forget) await ask({ action: 'forget', offer: offer.offer });
  await page({ close: true });
}

function showTarget() {
  const updating = $('target').value !== '';
  $('names').hidden = updating;
  $('heading').textContent = updating ? 'Cập nhật mật khẩu?' : 'Lưu tài khoản mới?';
  $('save').textContent = updating ? 'Cập nhật' : 'Lưu';
}

if (!offer) {
  await page({ close: true });
} else {
  $('icon').src = favicon(offer.host);
  $('site').textContent = offer.host;
  $('title').value = offer.title;
  $('login').value = offer.login;
  for (const item of offer.items) $('target').append(new Option([item.title, item.login].filter(Boolean).join(' · ') + (item.exact ? '' : ` (${item.host})`), item.uuid));
  $('target').append(new Option('Tạo mục mới', ''));
  $('target').value = offer.state === 'update' ? offer.items[0].uuid : '';
  $('targets').hidden = !offer.items.length;
  $('target').addEventListener('change', showTarget);
  showTarget();

  let action = 'save';
  $('form').addEventListener('submit', async (event) => {
    event.preventDefault();
    if (!event.isTrusted || !visible(250) || $('save').disabled) return;
    if (action === 'open') return ask({ action: 'open' }).then(() => { action = 'save'; showTarget(); });
    $('save').disabled = true;
    const uuid = $('target').value || undefined;
    const answer = await ask({ action: 'save', offer: offer.offer, uuid, title: $('title').value, login: $('login').value });
    $('save').disabled = false;
    if (answer.ok) return finish(false);
    const { text, button, run } = explain(answer);
    $('problem').textContent = text;
    $('problem').hidden = false;
    if (run === 'open') {
      action = 'open';
      $('save').textContent = button;
    }
  });
  $('later').addEventListener('click', (event) => { if (event.isTrusted) finish(true); });
  $('never').addEventListener('click', async (event) => {
    if (!event.isTrusted || !visible(250)) return;
    const { never = [] } = await chrome.storage.local.get('never');
    await chrome.storage.local.set({ never: [...new Set([...never, offer.host])] });
    await finish(true);
  });
}
