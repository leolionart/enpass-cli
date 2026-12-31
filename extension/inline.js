// The button inside sign-in fields and the menu under them. The menu is a page of the extension in a frame
// of its own, so the website can neither read the accounts in it nor click them.
(() => {
  const companion = globalThis.enpassCompanion;
  if (!companion || companion.inline) return;
  companion.inline = true;
  // only the site in the address bar: an embedded site must not ask in its name
  try {
    if (window.top.location.origin !== location.origin) return;
  } catch { return; }

  const SIZE = 24;
  let field = null;
  let kind = null;
  let button = null;
  let menu = null;
  let highlighted = false;
  let frame = 0;
  let type = '';
  let waiting = 0;

  /** An element above everything on the page, whose inside and style the page cannot touch. */
  function layer(width, height, css, content) {
    const host = document.createElement('div');
    host.popover = 'manual';
    const root = host.attachShadow({ mode: 'closed' });
    const style = document.createElement('style');
    style.textContent = `:host { all: initial !important; position: fixed !important; display: block !important; margin: 0 !important;
      padding: 0 !important; border: 0 !important; background: none !important; overflow: visible !important; } ${css}`;
    root.append(style, content);
    // a click here is not a click outside the page's own dialog
    for (const type of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click']) root.addEventListener(type, (event) => event.stopPropagation());
    // everything outside an open modal dialog is dead to the mouse
    (field?.closest('dialog[open]') ?? document.documentElement).append(host);
    host.showPopover();
    // in here rather than on the element, where the page could change it
    const rule = style.sheet.cssRules[0].style;
    const place = (left, top, w = width, h = height) => {
      for (const [name, value] of Object.entries({ left, top, width: w, height: h, right: 'auto', bottom: 'auto' })) {
        const text = typeof value === 'number' ? `${Math.round(value)}px` : value;
        if (rule.getPropertyValue(name) !== text) rule.setProperty(name, text, 'important');
      }
    };
    return { host, content, place, height, remove: () => host.remove() };
  }

  function showButton() {
    const element = document.createElement('button');
    element.type = 'button';
    element.tabIndex = -1;
    element.title = 'Companion for Enpass';
    element.setAttribute('aria-label', 'Chọn tài khoản từ Companion for Enpass');
    element.innerHTML = `<svg viewBox="0 0 24 24" width="${SIZE}" height="${SIZE}" aria-hidden="true"><rect width="24" height="24" rx="6" fill="#0f5a75"/>
      <g fill="none" stroke="#fff" stroke-width="2" stroke-linecap="round"><circle cx="9.5" cy="9.5" r="3"/><path d="m11.8 11.8 5 5m-2-2 1.6-1.6"/></g></svg>`;
    // keeps the focus, and with it the caret, in the field
    element.addEventListener('pointerdown', (event) => event.preventDefault());
    element.addEventListener('mousedown', (event) => event.preventDefault());
    element.addEventListener('click', (event) => {
      if (!event.isTrusted) return;
      if (menu) closeMenu(); else openMenu();
    });
    button = layer(SIZE, SIZE, `button { all: initial; display: block; width: ${SIZE}px; height: ${SIZE}px; cursor: pointer; }
      button:hover { filter: brightness(1.25); }`, element);
    button.shift = null;
  }

  /** Leaves room for what the site has at the end of the field, such as an eye to show the password. */
  function freeShift(box) {
    const root = field.getRootNode();
    for (const shift of [0, 34, 68]) {
      if (box.width < 120 + shift) break;
      const seen = root.elementsFromPoint(box.right - shift - 8 - SIZE / 2, box.top + box.height / 2)
        .find((element) => element !== button.host && element !== menu?.host);
      if (!seen || seen === field || seen.contains(field)) return shift;
    }
    return 0;
  }

  function follow() {
    frame = 0;
    if (!field) return;
    const box = field.getBoundingClientRect();
    const input = field;
    if (!field.isConnected || box.width < 2 || !field.checkVisibility({ visibilityProperty: true })) {
      leave();
      return awaitReady(input);
    }
    // the same field now asks for something else, such as the password after the account
    if (field.type !== type) {
      type = field.type;
      if (companion.kind(field) !== kind) {
        leave();
        enter(input);
        return;
      }
    }
    button.shift ??= freeShift(box);
    button.place(box.right - button.shift - 8 - SIZE, box.top + (box.height - SIZE) / 2);
    if (menu) {
      const width = Math.min(Math.max(box.width, 280), 360, innerWidth - 16);
      const below = box.bottom + 6;
      const fits = below + menu.height <= innerHeight || box.top < menu.height;
      menu.place(Math.min(Math.max(box.left, 8), innerWidth - width - 8), fits ? below : box.top - 6 - menu.height, width, menu.height);
    }
    frame = requestAnimationFrame(follow);
  }

  function openMenu() {
    if (!field || menu) return;
    const content = document.createElement('iframe');
    content.src = chrome.runtime.getURL('menu.html') + (kind === 'code' || kind === 'new' ? `#${kind}` : '');
    content.title = 'Companion for Enpass';
    highlighted = false;
    menu = layer(300, 64, `iframe { display: block; width: 100%; height: 100%; border: 0; border-radius: 12px; background: transparent; color-scheme: normal;
      box-shadow: 0 0 0 1px rgb(0 0 0 / .12), 0 10px 32px rgb(0 0 0 / .24); }`, content);
  }

  function closeMenu() {
    menu?.remove();
    menu = null;
  }

  function leave() {
    cancelAnimationFrame(frame);
    frame = 0;
    closeMenu();
    button?.remove();
    button = null;
    field = null;
  }

  /** Tries again once a field that has the focus already can be used: it may still be fading in or be locked for a moment. */
  function awaitReady(input) {
    clearInterval(waiting);
    const since = Date.now();
    waiting = setInterval(() => {
      if (!input.isConnected || !input.matches(':focus') || Date.now() - since > 10_000) clearInterval(waiting);
      else if (companion.ready(input)) enter(input);
    }, 100);
  }

  async function enter(input) {
    clearInterval(waiting);
    const found = companion.kind(input);
    if (!found) {
      leave();
      if (!companion.ready(input)) awaitReady(input);
      return;
    }
    if (field !== input) {
      leave();
      field = input;
      kind = found;
      type = input.type;
      companion.field = input;
      showButton();
      follow();
    }
    await offer();
  }

  /** Opens by itself only when there is something to choose or to do. */
  async function offer() {
    const asked = field;
    const quiet = () => Date.now() < companion.quietUntil || companion.justFilled(asked);
    if (menu || quiet()) return;
    let answer;
    try {
      answer = await chrome.runtime.sendMessage({ to: 'background', action: 'peek', kind });
    } catch {
      return leave(); // the extension was updated: its next version takes over
    }
    if (answer?.offer && field === asked && field.matches(':focus') && !quiet()) openMenu();
  }

  // the page now waits for a passkey, which may be there where no password was
  companion.passkeyOffered = () => { if (field?.matches(':focus')) offer(); };

  const inputOf = (event) => {
    const [target] = event.composedPath();
    return target instanceof HTMLInputElement ? target : null;
  };

  document.addEventListener('focusin', (event) => {
    const input = inputOf(event);
    if (input) enter(input);
  }, true);
  // a second click on a field that already has the focus
  document.addEventListener('pointerdown', (event) => {
    if (menu && event.composedPath()[0] !== field && event.target !== menu.host && event.target !== button?.host) closeMenu();
    if (event.isTrusted && field && inputOf(event) === field && field.matches(':focus')) offer();
  }, true);
  document.addEventListener('focusout', () => {
    setTimeout(() => {
      if (!field || field.matches(':focus') || !document.hasFocus()) return;
      if (menu && document.activeElement === menu.host) return;
      leave();
    }, 100);
  }, true);

  document.addEventListener('keydown', (event) => {
    if (!menu || !event.isTrusted) return;
    const send = () => {
      event.preventDefault();
      event.stopImmediatePropagation();
      chrome.runtime.sendMessage({ to: 'menu', key: event.key }).catch(() => {});
    };
    if (event.key === 'ArrowDown' || event.key === 'ArrowUp') {
      highlighted = true;
      send();
    } else if (event.key === 'Enter' && highlighted) {
      send();
    } else if (event.key === 'Escape') {
      event.preventDefault();
      event.stopImmediatePropagation();
      closeMenu();
    } else if (event.key.length === 1 && !event.metaKey && !event.ctrlKey) {
      closeMenu(); // typing it by hand
    }
  }, true);

  chrome.runtime.onMessage.addListener((message, sender) => {
    if (sender.id !== chrome.runtime.id || message.to !== 'page') return;
    if (message.part === 'save') return onSave(message);
    if (!menu) return;
    if (message.close) closeMenu();
    if (message.back) {
      companion.quietUntil = Date.now() + 500;
      field?.focus();
    }
    if (message.height && menu) menu.height = Math.min(Math.max(message.height, 44), 380);
  });

  // ---- Saving what was typed

  const FRAME = `iframe { display: block; width: 100%; height: 100%; border: 0; border-radius: 14px; background: transparent; color-scheme: normal;
    box-shadow: 0 0 0 1px rgb(0 0 0 / .12), 0 14px 40px rgb(0 0 0 / .28); }`;
  const SAVE_WIDTH = 340;
  let sent = null;
  let prompt = null;
  let watch = 0;

  function capture(near) {
    const typed = companion.typed(near instanceof HTMLInputElement ? near : companion.field?.isConnected ? companion.field : null);
    if (!typed || !(typed.login || typed.password)) return;
    const { login, password, fresh, source } = typed;
    // a click and the sending of the form it causes are one
    if (sent && sent.login === login && sent.password === password && Date.now() - sent.at < 3000) return;
    sent = { login, password, source, at: Date.now() };
    // what was sent before is settled by this one
    if (password) clearInterval(watch);
    setTimeout(() => { if (sent) sent.password = null; }, 3000);
    chrome.runtime.sendMessage({ to: 'background', action: 'captured', login, password, fresh }).catch(() => {});
  }

  const sends = /đăng nhập|đăng ký|tiếp|xác nhận|hoàn tất|lưu|cập nhật|đổi|tạo|log ?in|sign ?(in|up)|next|continue|submit|register|create|save|update|change|join/i;
  document.addEventListener('submit', (event) => {
    if (event.target instanceof HTMLFormElement) capture(event.target.querySelector('input[type=password]') ?? null);
  }, true);
  document.addEventListener('click', (event) => {
    if (!event.isTrusted) return;
    const pressed = event.composedPath().find((element) => element instanceof Element && element.matches('button, input[type=submit], input[type=button], [role=button], a'));
    if (pressed && (pressed.type === 'submit' && pressed.form || sends.test(pressed.textContent || pressed.value || ''))) {
      capture(pressed.form?.querySelector('input[type=password]') ?? null);
    }
  }, true);
  document.addEventListener('keydown', (event) => {
    if (event.isTrusted && event.key === 'Enter' && !event.isComposing && !event.defaultPrevented && inputOf(event) && companion.kind(inputOf(event))) capture(inputOf(event));
  }, true);

  const placePrompt = () => prompt?.place(Math.max(innerWidth - SAVE_WIDTH - 16, 8), 16, Math.min(SAVE_WIDTH, innerWidth - 16), prompt.height);

  function showPrompt() {
    clearInterval(watch);
    if (prompt) prompt.remove();
    const content = document.createElement('iframe');
    content.src = chrome.runtime.getURL('save.html');
    content.title = 'Companion for Enpass';
    prompt = layer(SAVE_WIDTH, 200, FRAME, content);
    placePrompt();
  }
  addEventListener('resize', placePrompt);

  /** Asks once the sign-in seems to have worked: while the page keeps asking for the password, it has not. */
  function askWhen(ready) {
    clearInterval(watch);
    const since = Date.now();
    watch = setInterval(() => {
      // time for a code or a confirmation on the phone; the offer itself is not kept longer
      if (Date.now() - since > 5 * 60_000) clearInterval(watch);
      else if (ready(Date.now() - since)) showPrompt();
    }, 300);
  }

  function onSave(message) {
    if (window !== window.top) return;
    if (message.close) {
      prompt?.remove();
      prompt = null;
    }
    if (message.height && prompt) {
      prompt.height = Math.min(Math.max(message.height, 60), 460);
      placePrompt();
    }
    // the answer came after the sign-in had already led to this page
    if (message.offer && !sent) return arrived(message);
    if (message.offer) {
      const source = sent.source;
      const left = () => !source || !source.isConnected || !source.checkVisibility({ opacityProperty: true, visibilityProperty: true });
      let since = null;
      // a page that draws its form again after a wrong password takes the field away for a moment too
      const gone = () => {
        since = left() && (message.fresh || !companion.asksPassword()) ? since ?? Date.now() : null;
        return since !== null && Date.now() - since > 600;
      };
      // a page to change a password often stays as it is
      askWhen((passed) => (message.fresh && passed > 1500) || gone());
    }
  }

  /** An offer from the page before this one. */
  function arrived({ fresh }) {
    askWhen((passed) => {
      if (passed > 600 && !companion.asksPassword()) return true;
      // sent, and asked again: it was wrong, and must not be offered on some later page
      if (passed > 2500 && !fresh) {
        clearInterval(watch);
        chrome.runtime.sendMessage({ to: 'background', action: 'rejected' }).catch(() => {});
      }
      return false;
    });
  }

  if (window === window.top) {
    chrome.runtime.sendMessage({ to: 'background', action: 'pending' })
      .then((answer) => { if (answer?.offer) arrived(answer); }).catch(() => {});
  }

  // a field the page focused before this script ran
  const active = document.activeElement;
  if (active instanceof HTMLInputElement) enter(active);
})();
