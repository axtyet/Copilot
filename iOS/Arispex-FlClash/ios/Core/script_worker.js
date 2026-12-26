// One module script, in a worker or a frame of its own: upstream's prelude over a `__native` that asks the Core.
(() => {
  const run = globalThis.name;
  const { XMLHttpRequest, fetch, setTimeout, clearTimeout, importScripts, postMessage } = globalThis;
  const encode = (text) => new Encoder().encode(text);
  const Encoder = globalThis.TextEncoder;
  const Decoder = globalThis.TextDecoder;
  const decode = (data, fatal = false) => new Decoder('utf-8', { fatal, ignoreBOM: true }).decode(data);
  // Safari 16.4 brought these, and upstream's prelude calls the first.
  String.prototype.toWellFormed ??= function () {
    return decode(encode(this));
  };
  String.prototype.isWellFormed ??= function () {
    return this.toWellFormed() === String(this);
  };
  const at = (op) => `/${op}/${run}`;
  const MAX_REQUESTS = 20;
  const MAX_TIMERS = 64;
  const DAY = 24 * 3600 * 1000;
  const LOG_UNITS = 8194;
  const PIECE = 512 << 10;

  const ask = (op, body = null) => {
    const request = new XMLHttpRequest();
    request.open('POST', at(op), false);
    request.responseType = 'arraybuffer';
    request.send(body);
    return request;
  };
  const tell = (op, body) => fetch(at(op), { method: 'POST', body });

  // The head's length, the head, whether a body follows, and the body.
  const frame = (head, body) => {
    const text = encode(head);
    const data = typeof body === 'string' ? encode(body) : body;
    const out = new Uint8Array(5 + text.length + (data ? data.length : 0));
    new DataView(out.buffer).setUint32(0, text.length, true);
    out.set(text, 4);
    out[4 + text.length] = data ? 1 : 0;
    if (data) out.set(data, 5 + text.length);
    return out;
  };

  // Bodies cross in pieces, each asked for once the last has arrived: what is on its way counts toward the
  // packet tunnel's memory.
  const pull = () => {
    const first = ask('body', '0');
    if (first.status !== 200 && first.status !== 201) return undefined;
    const head = Number(first.getResponseHeader('X-Head'));
    const size = Number(decode(new Uint8Array(first.response, 0, head)));
    const all = new Uint8Array(size);
    let piece = new Uint8Array(first.response, head);
    let at = 0;
    for (;;) {
      all.set(piece, at);
      at += piece.length;
      if (at >= size || piece.length === 0) return shown(first.status, all);
      piece = new Uint8Array(ask('body', String(at)).response, head);
    }
  };
  const push = (body) => {
    const data = typeof body === 'string' ? encode(body) : body;
    for (let at = 0; at < data.length; at += PIECE) ask('put', frame(String(data.length), data.subarray(at, at + PIECE)));
    return data.subarray(0, 0);
  };

  // The statuses the Core answers a body with: 200 as text, 201 as bytes, any other without one.
  const shown = (status, data) => {
    if (status === 200) return decode(data);
    return status === 201 ? new Uint8Array(data) : undefined;
  };

  let result;
  let failure;
  let over = false;
  let requests = 0;
  const waiting = [];
  const timers = new Map();

  const describe = (thrown) => {
    const text = thrown instanceof Error ? (thrown.name ? `${thrown.name}: ${thrown.message}` : thrown.message) : String(thrown);
    return text.split('\n')[0];
  };
  const end = (op, body) => {
    over = true;
    const close = () => postMessage(0);
    tell(op, body).then(close, close);
  };
  // A task of its own, which starts once every promise job of the last step has run.
  const channel = new MessageChannel();
  channel.port1.onmessage = () => {
    if (over) return;
    if (failure !== undefined) end('fail', failure);
    else if (result) end('done', frame(result[0], result[1] && push(result[1])));
    else if (timers.size === 0 && requests === 0) end('fail', 'the script ended without calling $done');
  };
  const step = (work) => {
    if (over) return;
    try {
      work();
    } catch (thrown) {
      if (!result) failure ??= describe(thrown);
    }
    channel.port2.postMessage(0);
  };

  // A timer set by a timer, some ten deep, waits up to a second in a hidden page; one set from a message does not.
  const alarms = new MessageChannel();
  const unset = [];
  alarms.port1.onmessage = () => unset.shift()();

  const input = decode(ask('input').response);
  const body = pull();

  const native = {
    input: () => input,
    body: () => body,
    done: (json, data) => {
      result ??= [json, data];
    },
    utf8Encode: encode,
    utf8Decode: (data, fatal) => {
      try {
        return decode(data, fatal);
      } catch (e) {
        return undefined;
      }
    },
    timer: (id, ms) => {
      if (timers.size >= MAX_TIMERS) throw new Error(`more than ${MAX_TIMERS} timers are pending`);
      const delay = ms > 0 ? (ms < DAY ? ms : DAY) : 0;
      const fire = () => {
        timers.delete(id);
        step(() => globalThis.__fire(id));
      };
      timers.set(id, 0);
      unset.push(() => timers.has(id) && timers.set(id, setTimeout(fire, delay)));
      alarms.port2.postMessage(0);
    },
    cancel: (id) => {
      clearTimeout(timers.get(id));
      timers.delete(id);
    },
    log: (level, text) => {
      tell('log', frame(level, text.slice(0, LOG_UNITS)));
    },
    notify: (...parts) => {
      tell('notify', JSON.stringify(parts.map((part) => part.toWellFormed())));
    },
    read: (key) => {
      const answer = ask('read', key);
      return shown(answer.status, answer.response);
    },
    write: (key, value) => ask('write', frame(key, value)).status === 200,
    remove: (key) => ask('remove', key).status === 200,
    ungzip: (data) => {
      const answer = ask('ungzip', data);
      return shown(answer.status, answer.response);
    },
    http: (id, json, data) => {
      if (typeof data === 'string' && !data.isWellFormed()) throw new TypeError('the body has an unpaired surrogate');
      if (requests >= MAX_REQUESTS) {
        waiting.push([id, json, data]);
        return;
      }
      requests += 1;
      const reply = async () => {
        const answer = await tell('http', frame(json, data));
        const size = Number(answer.headers.get('X-Head'));
        const all = await answer.arrayBuffer();
        return [decode(new Uint8Array(all, 0, size)), shown(answer.status, all.slice(size))];
      };
      const done = (head, data) => {
        requests -= 1;
        if (waiting.length > 0) native.http(...waiting.shift());
        step(() => globalThis.__httpDone(id, head, data));
      };
      reply().then(
        ([head, data]) => done(head, data),
        (error) => done(JSON.stringify({ error: describe(error) })),
      );
    },
  };

  // The language, and what of the web the apps' own engines have; requests go through the Core alone.
  const LANGUAGE = new Set(
    (
      'globalThis Infinity NaN undefined eval isFinite isNaN parseFloat parseInt decodeURI decodeURIComponent encodeURI ' +
      'encodeURIComponent escape unescape Object Function Boolean Symbol Error AggregateError EvalError RangeError ' +
      'ReferenceError SyntaxError TypeError URIError SuppressedError Number BigInt Math Date Intl String RegExp Array ' +
      'Int8Array Uint8Array Uint8ClampedArray Int16Array Uint16Array Int32Array Uint32Array BigInt64Array BigUint64Array ' +
      'Float16Array Float32Array Float64Array Map Set WeakMap WeakSet WeakRef FinalizationRegistry ArrayBuffer ' +
      'SharedArrayBuffer DataView Atomics JSON Promise Proxy Reflect Iterator DisposableStack AsyncDisposableStack ' +
      'queueMicrotask performance URL URLSearchParams CompressionStream DecompressionStream TextEncoder TextDecoder ' +
      'crypto Crypto CryptoKey SubtleCrypto structuredClone Headers Request Response AbortController AbortSignal Blob ' +
      'FormData ReadableStream WritableStream TransformStream DOMException Event EventTarget'
    ).split(' '),
  );
  // What a frame has besides, to edit the documents a script parses.
  const DOCUMENT = /^(DOMParser|XMLSerializer|XPath\w+|Node\w*|NamedNodeMap|\w*Element|\w*Document\w*|\w*Collection|Text|Comment|Attr|TreeWalker|DOMTokenList|DOMStringMap)$/;
  for (let scope = globalThis; scope && scope !== Object.prototype; scope = Object.getPrototypeOf(scope)) {
    for (const name of Object.getOwnPropertyNames(scope)) {
      if (!LANGUAGE.has(name) && !DOCUMENT.test(name)) delete scope[name];
    }
  }
  // A frame's own document, window and location cannot be deleted, so its script finds them undefined.
  const own = Object.getOwnPropertyNames(globalThis).filter((name) => !LANGUAGE.has(name) && !DOCUMENT.test(name));
  const evaluate = globalThis.eval;
  const load = (op) => {
    if (importScripts) return importScripts(at(op));
    const source = decode(ask(op).response);
    evaluate(op === 'prelude' ? source : `(function(${own}){return (function(){${source}\n}).call(globalThis)})()`);
  };

  globalThis.__native = native;
  load('prelude');
  step(() => {
    try {
      load('program');
    } catch (thrown) {
      // Scripts written for Surge, Loon and Quantumult X return from their top level.
      if (!(thrown instanceof SyntaxError)) throw thrown;
      const returns = /^return statements/i.test(thrown.message);
      const forms = returns ? ['wrapped', 'awaited'] : ['awaited'];
      const read = forms.some((form) => {
        try {
          load(form);
          return true;
        } catch (again) {
          if (!(again instanceof SyntaxError)) throw again;
          return false;
        }
      });
      if (!read) throw thrown;
      globalThis.__awaited?.catch((error) => step(() => {
        throw error;
      }));
    }
  });
})();
