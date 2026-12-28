import { ask, status } from './core.js';

const $ = (id) => document.getElementById(id);
const sleep = (milliseconds) => new Promise((resolve) => setTimeout(resolve, milliseconds));

/** The step on screen. Each does its part by itself once; its button does it again. */
let stage = '';

function show(name, { heading, text, button, run, download = false }) {
  stage = name;
  $('heading').textContent = heading;
  $('text').textContent = text;
  $('form').hidden = name !== 'code';
  $('problem').hidden = true;
  $('action').hidden = !button;
  $('action').textContent = button ?? '';
  $('action').onclick = run ?? null;
  $('download').hidden = !download;
}

function problem(text) {
  $('problem').textContent = text;
  $('problem').hidden = !text;
}

/** Asks the app for a code, which it shows on the screen and never sends here. */
async function requestCode() {
  const answer = await ask({ action: 'pair' });
  if (answer.ok && answer.state === 'code') {
    show('code', {
      heading: 'Nhập mã kết nối', text: 'Gõ mã 6 số mà Enpass Companion vừa hiện ở góc trên màn hình.', button: 'Gửi mã khác', run: requestCode,
    });
    $('code').disabled = false;
    $('code').value = '';
    $('code').focus();
  } else if (answer.code === 'failed') {
    // an app from before the code: it asks in a dialog of its own
    show('old', { heading: 'Cho phép trong Enpass Companion', text: 'App đang hỏi cho phép trình duyệt này. Bấm Cho phép trong hộp thoại đó.' });
    const { code } = await ask({ action: 'list', url: 'https://connect.invalid/' });
    if (code === 'denied') show('old', { heading: 'Chưa được phép', text: 'Trình duyệt này chưa được phép lấy mật khẩu.', button: 'Hỏi lại', run: requestCode });
  } else if (!answer.ok) {
    stage = ''; // locked or closed meanwhile: the next look tells
  }
}

const steps = {
  disconnected: () => show('disconnected', {
    heading: 'Mở Enpass Companion để kết nối', text: 'Trình duyệt có thể hỏi có mở app không, hãy đồng ý. Nếu không có gì xảy ra, mở app rồi vào Cài đặt → Trình duyệt và bấm Kết nối. Trang này tự đi tiếp.',
    button: 'Mở Enpass Companion', run: () => { location.href = 'enpass-companion://connect'; }, download: true,
  }),
  not_running() {
    const run = () => ask({ action: 'open' });
    show('not_running', { heading: 'Đang mở Enpass Companion…', text: 'Trang này tự đi tiếp khi app chạy.', button: 'Mở lại', run });
    run();
  },
  locked() {
    const run = () => ask({ action: 'unlock' });
    show('locked', { heading: 'Mở khóa vault', text: 'Mở khóa trong Enpass Companion. Trang này tự đi tiếp.', button: 'Mở khóa', run });
    run();
  },
  unapproved: requestCode,
};

async function submit() {
  const pin = $('code').value.replace(/\D/g, '');
  if (pin.length !== 6 || $('code').disabled) return;
  $('code').disabled = true;
  const answer = await ask({ action: 'pair', pin });
  if (answer.ok) return;
  $('code').value = '';
  problem(answer.error);
  // a used-up code takes a new one, asked for by the user: they may have cancelled it in the app
  if (answer.code !== 'expired_code') {
    $('code').disabled = false;
    $('code').focus();
  }
}

$('code').addEventListener('input', () => { problem(''); submit(); });
$('form').addEventListener('submit', (event) => { event.preventDefault(); submit(); });

for (;;) {
  const answer = await status();
  if (answer.ok) break;
  // the code and the old dialog stay up while the answer is still "not allowed"
  const waiting = answer.code === 'unapproved' && ['code', 'old'].includes(stage);
  if (!waiting && stage !== answer.code) {
    if (steps[answer.code]) await steps[answer.code]();
    else show('failed', { heading: 'Chưa kết nối được', text: answer.error ?? 'Có lỗi không rõ.' });
  }
  await sleep(1200);
}
show('done', { heading: 'Đã kết nối', text: 'Bấm vào ô đăng nhập ở trang bất kỳ để chọn tài khoản.' });
await ask({ action: 'hello', version: chrome.runtime.getManifest().version });
await sleep(2500);
window.close();
