// Passkeys through macOS. Replaces navigator.credentials.create/get for public-key credentials
// so the request goes to Apple's passkey sheet (iCloud Keychain, passwords apps, a phone, or a
// security key) instead of the engine's own, which can't reach iCloud Keychain.
//
// A function expression: Embark calls it with send(json, reply), which hands a message to the
// app and calls reply(json) with its answer. The app checks which site is asking from the frame
// the message came from, never from anything in the message. The engine's own implementation
// is used when the app answers {"fallback":true}, such as for cross-origin frames.
(function (send) {
  'use strict';
  const container = navigator.credentials;
  // Sandboxed frames have no origin of their own to sign in for.
  if (!container || !window.isSecureContext || window.origin === 'null' || window.__embarkPasskeys) return;
  Object.defineProperty(window, '__embarkPasskeys', { value: true });
  // Chromium runs this as the page's context is created, before it adds secure-context
  // interfaces such as PublicKeyCredential. navigator.credentials is there already, so create
  // and get are replaced now and PublicKeyCredential's own methods once it appears (a task later).
  let PKC = window.PublicKeyCredential;

  const engineCreate = container.create.bind(container);
  const engineGet = container.get.bind(container);
  let engineUVPAA, engineCapabilities;
  const parse = JSON.parse, stringify = JSON.stringify;
  const fromCharCode = String.fromCharCode;

  // MARK: Buffers

  const bytesOf = (source) => {
    if (source instanceof ArrayBuffer) return new Uint8Array(source);
    if (ArrayBuffer.isView(source)) return new Uint8Array(source.buffer, source.byteOffset, source.byteLength);
    if (typeof SharedArrayBuffer !== 'undefined' && source instanceof SharedArrayBuffer) return new Uint8Array(source);
    throw new TypeError('Expected a BufferSource');
  };

  const encode = (source) => {
    const bytes = bytesOf(source);
    let binary = '';
    for (let i = 0; i < bytes.length; i += 0x8000) binary += fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  };

  const decode = (text) => {
    const binary = atob(text.replace(/-/g, '+').replace(/_/g, '/'));
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
    return bytes.buffer;
  };

  const descriptors = (list) => (list || []).map((d) => ({
    type: d.type, id: encode(d.id), transports: d.transports ? Array.from(d.transports) : undefined,
  }));

  // MARK: Options to JSON

  const creationJSON = (o) => ({
    rp: { id: o.rp?.id, name: String(o.rp?.name ?? '') },
    user: { id: encode(o.user.id), name: String(o.user.name ?? ''), displayName: String(o.user.displayName ?? '') },
    challenge: encode(o.challenge),
    pubKeyCredParams: (o.pubKeyCredParams || []).map((p) => ({ type: p.type, alg: Number(p.alg) })),
    excludeCredentials: descriptors(o.excludeCredentials),
    authenticatorSelection: o.authenticatorSelection ? {
      authenticatorAttachment: o.authenticatorSelection.authenticatorAttachment,
      residentKey: o.authenticatorSelection.residentKey,
      requireResidentKey: o.authenticatorSelection.requireResidentKey,
      userVerification: o.authenticatorSelection.userVerification,
    } : undefined,
    attestation: o.attestation,
    extensions: { credProps: !!o.extensions?.credProps },
  });

  const requestJSON = (o) => ({
    challenge: encode(o.challenge),
    rpId: o.rpId,
    allowCredentials: descriptors(o.allowCredentials),
    userVerification: o.userVerification,
    extensions: o.extensions?.appid ? { appid: String(o.extensions.appid) } : undefined,
  });

  // MARK: Credentials

  const define = (object, values) => {
    for (const [name, value] of Object.entries(values)) {
      Object.defineProperty(object, name, { value, enumerable: typeof value !== 'function', configurable: true });
    }
    return object;
  };

  const optional = (text) => (text == null ? null : decode(text));

  const makeCredential = (json, isCreation) => {
    const r = json.response;
    const ResponseType = isCreation ? window.AuthenticatorAttestationResponse : window.AuthenticatorAssertionResponse;
    const response = Object.create(ResponseType?.prototype ?? Object.prototype);
    let responseJSON;
    if (isCreation) {
      const authenticatorData = optional(r.authenticatorData), publicKey = optional(r.publicKey);
      define(response, {
        clientDataJSON: decode(r.clientDataJSON),
        attestationObject: decode(r.attestationObject),
        getTransports: () => Array.from(r.transports || []),
        getAuthenticatorData: () => authenticatorData,
        getPublicKey: () => publicKey,
        getPublicKeyAlgorithm: () => r.publicKeyAlgorithm ?? -7,
      });
      responseJSON = {
        clientDataJSON: r.clientDataJSON, attestationObject: r.attestationObject, transports: r.transports || [],
        authenticatorData: r.authenticatorData, publicKey: r.publicKey, publicKeyAlgorithm: r.publicKeyAlgorithm ?? -7,
      };
    } else {
      define(response, {
        clientDataJSON: decode(r.clientDataJSON),
        authenticatorData: decode(r.authenticatorData),
        signature: decode(r.signature),
        userHandle: optional(r.userHandle),
      });
      responseJSON = {
        clientDataJSON: r.clientDataJSON, authenticatorData: r.authenticatorData, signature: r.signature,
        userHandle: r.userHandle ?? undefined,
      };
    }
    const credential = Object.create((PKC ?? window.PublicKeyCredential)?.prototype ?? Object.prototype);
    const extensions = json.clientExtensionResults || {};
    define(credential, {
      id: json.id,
      rawId: decode(json.rawId),
      type: 'public-key',
      authenticatorAttachment: json.authenticatorAttachment ?? null,
      response,
      getClientExtensionResults: () => parse(stringify(extensions)),
      toJSON: () => ({
        id: json.id, rawId: json.rawId, type: 'public-key', authenticatorAttachment: json.authenticatorAttachment ?? undefined,
        response: responseJSON, clientExtensionResults: parse(stringify(extensions)),
      }),
    });
    return credential;
  };

  // MARK: Requests

  let nextID = 0;

  // A page gets one request without a click or key press (some open the sheet right after
  // loading); after that each one needs one, so a page can't keep putting the sheet up. The
  // getter is taken now, before the page's scripts could replace it.
  const userActivation = navigator.userActivation;
  const isActiveGetter = (() => {
    try { return Object.getOwnPropertyDescriptor(Object.getPrototypeOf(userActivation), 'isActive').get; } catch (e) { return null; }
  })();
  const hasActivation = () => !isActiveGetter || isActiveGetter.call(userActivation);
  let usedRequestWithoutActivation = false;

  const call = (message) => new Promise((resolve) => send(stringify(message), (reply) => {
    try { resolve(parse(reply)); } catch (e) { resolve({ error: { name: 'UnknownError', message: 'No answer' } }); }
  }));

  const abortReason = (signal) => signal.reason ?? new DOMException('The operation was aborted.', 'AbortError');

  const run = (op, options, signal, fallback) => {
    if (signal?.aborted) return Promise.reject(abortReason(signal));
    if (!hasActivation()) {
      if (usedRequestWithoutActivation) {
        return Promise.reject(new DOMException('Passkeys need a click or key press on the page first.', 'NotAllowedError'));
      }
      usedRequestWithoutActivation = true;
    }
    const id = ++nextID;
    let message;
    try {
      message = op === 'create' ? { op, id, create: creationJSON(options) } : { op, id, get: requestJSON(options) };
    } catch (e) {
      return Promise.reject(e instanceof TypeError ? e : new TypeError(String(e?.message ?? e)));
    }
    return new Promise((resolve, reject) => {
      let settled = false;
      const onAbort = () => {
        if (settled) return;
        settled = true;
        send(stringify({ op: 'cancel', id }), () => {});
        reject(abortReason(signal));
      };
      signal?.addEventListener('abort', onAbort, { once: true });
      call(message).then((reply) => {
        if (settled) return;
        settled = true;
        signal?.removeEventListener('abort', onAbort);
        if (reply.fallback) resolve(fallback());
        else if (reply.error) reject(new DOMException(reply.error.message, reply.error.name));
        else resolve(makeCredential(reply.value, op === 'create'));
      });
    });
  };

  // Autofill-style sign-in (mediation "conditional") needs suggestions in the page's username
  // field, which macOS doesn't offer browsers. Like a browser without it, the request waits
  // quietly until the page cancels it, and the page shows its own passkey button.
  const waitForAbort = (signal) => new Promise((_, reject) => {
    if (signal?.aborted) reject(abortReason(signal));
    else signal?.addEventListener('abort', () => reject(abortReason(signal)), { once: true });
  });

  // MARK: Overrides

  const disguise = (fn, name) => {
    Object.defineProperty(fn, 'name', { value: name });
    Object.defineProperty(fn, 'toString', { value: () => `function ${name}() { [native code] }`, configurable: true, writable: true });
    return fn;
  };

  const proto = Object.getPrototypeOf(container);
  const create = disguise(function create(options) {
    if (!options || typeof options !== 'object' || !options.publicKey) return engineCreate(options);
    return run('create', options.publicKey, options.signal, () => engineCreate(options));
  }, 'create');
  const get = disguise(function get(options) {
    if (!options || typeof options !== 'object' || !options.publicKey) return engineGet(options);
    if (options.mediation === 'conditional') return waitForAbort(options.signal);
    return run('get', options.publicKey, options.signal, () => engineGet(options));
  }, 'get');
  Object.defineProperty(proto, 'create', { value: create, writable: true, configurable: true });
  Object.defineProperty(proto, 'get', { value: get, writable: true, configurable: true });

  const installStatics = () => {
    PKC = window.PublicKeyCredential;
    if (!PKC) return false;
    engineUVPAA = PKC.isUserVerifyingPlatformAuthenticatorAvailable?.bind(PKC);
    engineCapabilities = PKC.getClientCapabilities?.bind(PKC);
    let available;
    const isUVPAA = disguise(function isUserVerifyingPlatformAuthenticatorAvailable() {
      available ??= call({ op: 'available', id: 0 }).then((reply) => {
        if (reply.fallback) return engineUVPAA ? engineUVPAA() : false;
        return reply.value === true;
      });
      return available;
    }, 'isUserVerifyingPlatformAuthenticatorAvailable');
    Object.defineProperty(PKC, 'isUserVerifyingPlatformAuthenticatorAvailable', { value: isUVPAA, writable: true, configurable: true });

    if (PKC.isConditionalMediationAvailable) {
      const conditional = disguise(function isConditionalMediationAvailable() { return Promise.resolve(false); },
        'isConditionalMediationAvailable');
      Object.defineProperty(PKC, 'isConditionalMediationAvailable', { value: conditional, writable: true, configurable: true });
    }

    const capabilities = disguise(async function getClientCapabilities() {
      const base = engineCapabilities ? await engineCapabilities().catch(() => ({})) : {};
      const platform = await isUVPAA();
      // Only what the macOS sheet does: the engine's extensions and signals don't apply.
      const own = {};
      for (const key of Object.keys(base)) own[key] = false;
      return Object.assign(own, {
        conditionalCreate: false,
        conditionalGet: false,
        hybridTransport: platform,
        passkeyPlatformAuthenticator: platform,
        userVerifyingPlatformAuthenticator: platform,
        relatedOrigins: false,
        'extension:credProps': true,
        'extension:appid': true,
      });
    }, 'getClientCapabilities');
    Object.defineProperty(PKC, 'getClientCapabilities', { value: capabilities, writable: true, configurable: true });
    return true;
  };
  let tries = 0;
  const installSoon = () => { if (!installStatics() && ++tries < 20) setTimeout(installSoon, 0); };
  installSoon();
})
