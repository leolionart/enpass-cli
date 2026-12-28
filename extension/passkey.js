// Passes what passkey-page.js asks to the background, which adds where it came from.
document.addEventListener('enpass-companion-ask', (event) => {
  let request;
  try { request = JSON.parse(event.detail); } catch { return; }
  const { id, action, passkey } = request;
  const answer = (result) => document.dispatchEvent(new CustomEvent('enpass-companion-answer', { detail: JSON.stringify({ ...result, id }) }));
  // after an update of the extension this copy is cut off, and the page goes on with the browser
  if (!chrome.runtime?.id) return;
  event.preventDefault();
  chrome.runtime.sendMessage({ to: 'background', action: 'passkey', asked: action, passkey })
    .then((result) => answer(result ?? { ok: false }), () => answer({ ok: false }));
});
