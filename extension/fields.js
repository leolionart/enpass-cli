// Finds and fills sign-in fields. Runs beside the page, out of reach of its scripts, and only once per frame.
globalThis.enpassCompanion ??= (() => {
  const state = {
    /** The field the menu was opened for: clicking the menu takes the focus away from it. */
    field: null,
    /** After Escape in the menu, which gives the focus back to the field. */
    quietUntil: 0,
  };
  /** Password fields seen so far: the eye that shows what was typed turns one into a text field. */
  const secrets = new WeakSet();
  /** Fields just filled: that moves the focus to them, which must not open the menu again. */
  const filledAt = new WeakMap();

  function focusedElement() {
    let active = document.activeElement;
    while (active?.shadowRoot?.activeElement) active = active.shadowRoot.activeElement;
    return active instanceof HTMLInputElement ? active : state.field;
  }

  /** Whether something can be typed in it now. The second page of a sign-in often fades in with the focus already in its field. */
  state.ready = (input) => {
    if (input.disabled || input.readOnly) return false;
    const box = input.getBoundingClientRect();
    return box.width > 1 && box.height > 1
      && input.checkVisibility({ opacityProperty: true, visibilityProperty: true });
  };

  /** A field that changed its type since is another one to the user: some sites ask for the password where the account was. */
  state.justFilled = (input) => {
    const last = filledAt.get(input);
    return Boolean(last) && last.type === input.type && Date.now() - last.at < 1000;
  };

  function analyse(focused) {
    const inputs = [];
    (function collect(root) {
      for (const element of root.querySelectorAll('*')) {
        if (element instanceof HTMLInputElement) {
          inputs.push(element);
          if (element.type === 'password') secrets.add(element);
        }
        if (element.shadowRoot) collect(element.shadowRoot);
      }
    })(document);

    const usable = inputs.filter(state.ready);
    const hint = (input) => [input.name, input.id, input.autocomplete, input.placeholder, input.getAttribute('aria-label')]
      .join(' ').toLowerCase();
    const typed = (input) => ['text', 'email', 'tel', 'number', 'password'].includes(input.type);
    const isCode = (input) => typed(input) && (input.autocomplete === 'one-time-code'
      || /\b(otp|totp|2fa|mfa)\b|one.?time|verification.?code|auth(enticator)?.?code|mã xác/.test(hint(input).replace(/[_-]/g, ' ')));

    const codes = usable.filter(isCode);
    const passwords = usable.filter((input) => (input.type === 'password' || (input.type === 'text' && secrets.has(input))) && !isCode(input));
    // a sign-up or change-password form asks for a new password, never the stored one
    const joining = /sign ?up|register|create (an )?account|join|đăng ký|tạo tài khoản/;
    const signsUp = (form) => {
      // a button without a type comes last: it may as well be the one that shows the password
      const submit = form && (form.querySelector('[type=submit]') ?? [...form.querySelectorAll('button:not([type])')].at(-1));
      const text = (submit?.textContent || submit?.value || '').trim().toLowerCase();
      return joining.test(text || `${form?.id ?? ''} ${form?.getAttribute('action') ?? ''} ${location.pathname}`.toLowerCase().replace(/[_-]/g, ' '));
    };
    const old = (input) => input.autocomplete === 'current-password' || /current|old|hiện tại|cũ/.test(hint(input));
    const repeats = (input) => /confirm|repeat|retype|nhập lại|xác nhận/.test(hint(input));
    const isNew = (input) => input.autocomplete === 'new-password' || (!old(input) && (repeats(input)
      || /(^|[^a-z])new|passwordnew|mật khẩu mới/.test(hint(input))
      || passwords.some((other) => other !== input && other.form === input.form && repeats(other)) || signsUp(input.form)));
    const fresh = passwords.filter(isNew);
    const current = passwords.filter((input) => !isNew(input));
    const password = current.includes(focused) ? focused
      : current.find((input) => input.form && input.form === focused?.form) ?? current[0];

    const names = usable.filter((input) => ['text', 'email', 'tel'].includes(input.type) && !isCode(input) && !secrets.has(input)
      && input.role !== 'searchbox' && !/search|captcha|coupon|tìm/.test(hint(input)));
    /** The account field that goes with a password field. */
    const accountOf = (anchor) => {
      const before = names.filter((input) => input.form === anchor.form
        && input.compareDocumentPosition(anchor) & Node.DOCUMENT_POSITION_FOLLOWING);
      return before.find((input) => input.autocomplete.includes('username')) ?? before.findLast((input) => input.type === 'email') ?? before.at(-1);
    };
    let login;
    if (password) {
      login = accountOf(password);
    } else if (!passwords.length) {
      // the first page of a sign-in that asks for the password later
      const likely = names.filter((input) => input.type === 'email' || /user|login|email|account|identifier|webauthn|tài khoản/.test(hint(input)));
      login = likely.includes(focused) ? focused : likely.length === 1 ? likely[0]
        : likely.find((input) => input.autocomplete.includes('username'));
    }
    return { login, password, codes, fresh, accountOf };
  }

  function put(input, value) {
    filledAt.set(input, { type: input.type, at: Date.now() });
    input.focus();
    // frameworks replace the setter on the element, so use the browser's own
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value);
    input.dispatchEvent(new InputEvent('input', { bubbles: true, composed: true, inputType: 'insertText', data: value }));
    input.dispatchEvent(new Event('change', { bubbles: true, composed: true }));
  }

  /** Puts a new password in the field it was made for and the one that repeats it. */
  state.setNew = (origin, value) => {
    if (location.origin !== origin || !state.field) return null;
    const { fresh, accountOf } = analyse(state.field);
    if (!fresh.includes(state.field)) return null;
    const login = accountOf(state.field)?.value ?? '';
    for (const input of fresh.filter((other) => other.form === state.field.form)) put(input, value);
    return { login };
  };

  /** What a field is for: login, password, code, or nothing of ours. */
  state.kind = (input) => {
    const { login, password, codes, fresh } = analyse(input);
    return fresh.includes(input) ? 'new' : input === password ? 'password' : codes.includes(input) ? 'code' : input === login ? 'login' : null;
  };

  /** Whether the page still wants the stored password, which after signing in means that it failed. */
  state.asksPassword = () => Boolean(analyse(null).password);

  /** What is being sent: the account and password in the form, and whether the password is a new one. */
  state.typed = (near) => {
    const { login, password, fresh, accountOf } = analyse(near);
    const group = fresh.filter((input) => input.form === (near?.form ?? fresh[0]?.form));
    const filled = group.filter((input) => input.value);
    if (filled.length > 1 && filled.some((input) => input.value !== filled[0].value)) return null;
    const source = filled[0] ?? (password?.value ? password : null);
    const account = source ? accountOf(source) : login;
    // some sites keep the account of the step before in a field nobody sees
    const kept = source?.form?.querySelector('input[autocomplete~="username"], input[type="email"]');
    return { login: (account?.value || kept?.value || '').trim(), password: source?.value ?? '', fresh: Boolean(filled[0]), source };
  };

  /** Says what this frame asks for and, when given values, fills them. */
  state.signIn = (origin, values) => {
    // the tab may have moved on since the user asked
    if (location.origin !== origin) return { moved: true, needs: [], filled: [] };
    const focused = focusedElement();
    const { login, password, codes } = analyse(focused);
    const needs = [login && 'login', password && 'password', !password && codes.length && 'totp'].filter(Boolean);
    if (!values) return { needs, filled: [] };

    const filled = [];
    if (login && values.login) { put(login, values.login); filled.push('login'); }
    if (password && values.password) { put(password, values.password); filled.push('password'); }
    if (!password && codes.length && values.totp) {
      // one box per digit, or one for the whole code
      if (codes[0].maxLength === 1 && codes.length >= values.totp.length) {
        [...values.totp].forEach((digit, index) => put(codes[index], digit));
      } else {
        put(codes.includes(focused) ? focused : codes[0], values.totp);
      }
      filled.push('totp');
    }
    return { needs, filled };
  };
  return state;
})();
