// Runs among the page's own scripts, so that a site asking for a passkey is also offered those in the vault.
// Nothing here is trusted: the app takes the address from the browser and asks the user every time.
// Whatever is not ours goes to the browser as if this were not here.
(() => {
  const container = globalThis.CredentialsContainer?.prototype;
  if (!container || !globalThis.PublicKeyCredential || !isSecureContext) return;
  const native = { create: container.create, get: container.get };
  const waiting = new Map();
  let last = 0;

  const encode = (source) => {
    const bytes = ArrayBuffer.isView(source) ? new Uint8Array(source.buffer, source.byteOffset, source.byteLength) : new Uint8Array(source);
    let text = '';
    for (const byte of bytes) text += String.fromCharCode(byte);
    return btoa(text).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
  };
  const decode = (text) => Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), (letter) => letter.charCodeAt(0)).buffer;

  document.addEventListener('enpass-companion-answer', (event) => {
    let answer;
    try { answer = JSON.parse(event.detail); } catch { return; }
    waiting.get(answer.id)?.(answer);
    waiting.delete(answer.id);
  });

  function ask(action, passkey) {
    return new Promise((resolve) => {
      const id = ++last;
      waiting.set(id, resolve);
      // answered at once by the extension's side of the page; without it, straight to the browser
      if (document.dispatchEvent(new CustomEvent('enpass-companion-ask', { detail: JSON.stringify({ id, action, passkey }), cancelable: true }))) {
        waiting.delete(id);
        resolve({ ok: false, code: 'disconnected' });
      }
    });
  }

  function credential(answer, extensions) {
    const { credential: id, clientData, authenticatorData, attestation, publicKey, signature, userHandle } = answer;
    // writable: some sites, GitHub among them, put their own toJSON on the answer
    const define = (type, values) => Object.create(type.prototype, Object.fromEntries(
      Object.entries(values).map(([name, value]) => [name, { value, enumerable: true, writable: true, configurable: true }])));
    const response = attestation
      ? define(AuthenticatorAttestationResponse, {
        clientDataJSON: decode(clientData), attestationObject: decode(attestation),
        getAuthenticatorData: () => decode(authenticatorData), getPublicKey: () => decode(publicKey),
        getPublicKeyAlgorithm: () => -7, getTransports: () => ['hybrid', 'internal'],
      })
      : define(AuthenticatorAssertionResponse, {
        clientDataJSON: decode(clientData), authenticatorData: decode(authenticatorData),
        signature: decode(signature), userHandle: userHandle ? decode(userHandle) : null,
      });
    const results = attestation && extensions?.credProps ? { credProps: { rk: true } } : {};
    return define(PublicKeyCredential, {
      id, rawId: decode(id), type: 'public-key', authenticatorAttachment: 'platform', response,
      getClientExtensionResults: () => results,
      toJSON: () => ({
        id, rawId: id, type: 'public-key', authenticatorAttachment: 'platform', clientExtensionResults: results,
        response: attestation
          ? { clientDataJSON: clientData, attestationObject: attestation, authenticatorData, publicKey, publicKeyAlgorithm: -7, transports: ['hybrid', 'internal'] }
          : { clientDataJSON: clientData, authenticatorData, signature, ...(userHandle && { userHandle }) },
      }),
    });
  }

  /** What to ask the app, or null when the vault cannot help. */
  const wanted = {
    create({ publicKey: options, mediation }) {
      if (!options || mediation === 'conditional') return null;
      const { rp, user, challenge, pubKeyCredParams = [], authenticatorSelection = {}, excludeCredentials = [] } = options;
      if (authenticatorSelection.authenticatorAttachment === 'cross-platform') return null;
      if (pubKeyCredParams.length && !pubKeyCredParams.some(({ alg }) => alg === -7)) return null;
      return {
        site: rp.id, siteName: rp.name, challenge: encode(challenge), userHandle: encode(user.id), userName: user.name, displayName: user.displayName,
        credentials: excludeCredentials.map(({ id }) => encode(id)), verify: authenticatorSelection.userVerification,
      };
    },
    get({ publicKey: options, mediation }) {
      if (!options || mediation === 'silent') return null;
      const { rpId, challenge, allowCredentials = [], userVerification } = options;
      return { site: rpId, challenge: encode(challenge), credentials: allowCredentials.map(({ id }) => encode(id)), verify: userVerification };
    },
  };

  /**
   * Waits for a choice under a sign-in field: in our menu, or in the browser's own list, whichever comes first.
   * The browser always gets the request too, so nothing tells the page what is in the vault.
   */
  async function conditional(container, options, passkey) {
    const { signal } = options;
    signal?.throwIfAborted();
    const own = new AbortController();
    signal?.addEventListener('abort', () => own.abort(signal.reason), { once: true });
    const browser = native.get.call(container, { ...options, signal: own.signal });
    const chosen = ask('passkey_conditional', passkey);
    const id = last;
    const ours = chosen.then((answer) => (answer.ok && answer.passkey ? answer.passkey : new Promise(() => {})));
    const withdraw = () => {
      if (waiting.delete(id)) ask('passkey_withdrawn', { id }).catch(() => {});
    };
    try {
      const first = await Promise.race([ours.then((answer) => ({ answer })), browser.then((found) => ({ found }))]);
      if (!first.answer) return first.found;
      browser.catch(() => {});
      own.abort();
      return credential(first.answer, options.publicKey.extensions);
    } finally {
      withdraw();
    }
  }

  for (const name of ['create', 'get']) {
    const replacement = { async [name](options) {
      const pass = () => native[name].apply(this, arguments);
      let passkey = null;
      // an odd request gets the browser's own error
      try { passkey = wanted[name](options ?? {}); } catch { /* not ours */ }
      if (!passkey) return pass();
      if (options.mediation === 'conditional') return conditional(this, options, passkey);
      const { signal } = options;
      signal?.throwIfAborted();
      const aborted = new Promise((_, reject) => signal?.addEventListener('abort', () => reject(signal.reason), { once: true }));
      const answer = await Promise.race([ask(`passkey_${name}`, passkey), aborted]);
      if (answer.ok && answer.passkey) return credential(answer.passkey, options.publicKey.extensions);
      switch (answer.code) {
        case 'exists': throw new DOMException('The user already has a passkey for this account.', 'InvalidStateError');
        case 'cancelled':
        case 'error': throw new DOMException('The operation either timed out or was not allowed.', 'NotAllowedError');
        default: return pass();
      }
    } }[name];
    Object.defineProperty(container, name, { value: replacement, writable: true, enumerable: true, configurable: true });
  }

  const statics = globalThis.PublicKeyCredential;
  function replace(name, make) {
    const own = statics[name];
    if (typeof own !== 'function') return;
    const replacement = { [name](...given) { return make(() => own.apply(statics, given), ...given); } }[name];
    Object.defineProperty(statics, name, { value: replacement, writable: true, enumerable: true, configurable: true });
  }

  // On a Mac without Touch ID the browser may say no, and sites then hide their passkey button. The app can verify the user.
  const ready = () => Promise.race([
    ask('passkey_ready').then(({ ok }) => ok === true),
    new Promise((resolve) => { setTimeout(resolve, 2000, false); }),
  ]);
  replace('isUserVerifyingPlatformAuthenticatorAvailable', async (native) => await native() || ready());
  replace('getClientCapabilities', async (native) => {
    const found = await native();
    if (found.userVerifyingPlatformAuthenticator && found.passkeyPlatformAuthenticator) return found;
    return await ready() ? { ...found, userVerifyingPlatformAuthenticator: true, passkeyPlatformAuthenticator: true } : found;
  });

  // A site tells what became of its passkeys. The browser checks the values first, and the page gets only the browser's answer.
  const signals = {
    signalUnknownCredential: ['passkey_unknown', ({ rpId, credentialId }) => ({ site: rpId, credentials: [credentialId] })],
    signalAllAcceptedCredentials: ['passkey_accepted', ({ rpId, userId, allAcceptedCredentialIds }) => (
      { site: rpId, userHandle: userId, credentials: [...allAcceptedCredentialIds] })],
    signalCurrentUserDetails: ['passkey_renamed', ({ rpId, userId, name, displayName }) => (
      { site: rpId, userHandle: userId, userName: name, displayName })],
  };
  for (const [name, [action, told]] of Object.entries(signals)) {
    replace(name, async (native, options) => {
      const result = await native();
      try { ask(action, { ...told(options), challenge: '' }); } catch { /* the browser has it */ }
      return result;
    });
  }
})();
