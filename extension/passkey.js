// Passes what passkey-page.js asks to the background, which adds where it came from.
(() => {
  /** A request that waits for a choice in the menu under a sign-in field. */
  let offered = null;

  /** What the browser itself would insist on. Asked here, where the page cannot change the answer. */
  function permitted(action) {
    const name = action === 'passkey_create' ? 'publickey-credentials-create' : 'publickey-credentials-get';
    const policy = document.featurePolicy;
    if (window === window.top) return policy?.allowsFeature(name) ?? true;
    // a frame nobody touched, such as an advertisement, must not bring up a question
    return policy?.allowsFeature(name) === true && navigator.userActivation.hasBeenActive;
  }

  document.addEventListener('enpass-companion-ask', (event) => {
    let request;
    try { request = JSON.parse(event.detail); } catch { return; }
    const { id, action, passkey } = request;
    const answer = (result) => document.dispatchEvent(new CustomEvent('enpass-companion-answer', { detail: JSON.stringify({ ...result, id }) }));
    // after an update of the extension this copy is cut off, and the page goes on with the browser
    if (!chrome.runtime?.id) return;
    event.preventDefault();
    if (action === 'passkey_withdrawn') {
      if (offered?.id === passkey.id) offered = null;
      return;
    }
    const conditional = action === 'passkey_conditional';
    if (['passkey_create', 'passkey_get'].includes(action) && !permitted(action)) return answer({ ok: false });
    // nor may it report on its passkeys, which brings up a question too
    if (window !== window.top && ['passkey_unknown', 'passkey_accepted', 'passkey_renamed'].includes(action) && !navigator.userActivation.hasBeenActive) return answer({ ok: false });
    if (conditional) offered = { id, answer };
    // the frames around this one, as the browser knows them
    const ancestors = [...location.ancestorOrigins];
    chrome.runtime.sendMessage({ to: 'background', action: 'passkey', asked: action, id, passkey, ancestors }).then((result) => {
      if (!conditional) return answer(result ?? { ok: false });
      if (result?.ok && offered?.id === id) globalThis.enpassCompanion?.passkeyOffered?.();
    }, () => { if (!conditional) answer({ ok: false }); });
  });

  chrome.runtime.onMessage.addListener((message, sender, reply) => {
    if (sender.id !== chrome.runtime.id || message.to !== 'passkey') return;
    const waits = offered !== null && offered.id === message.id;
    if (waits && message.result) {
      offered.answer(message.result);
      offered = null;
    }
    reply(waits);
  });
})();
