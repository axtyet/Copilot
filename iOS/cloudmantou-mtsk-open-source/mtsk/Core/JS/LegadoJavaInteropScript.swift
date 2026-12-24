//
//  LegadoJavaInteropScript.swift
//  mtsk
//
//  Modular Rhino/Java Packages.* compatibility shims injected alongside
//  LegadoRuleEngine's prelude. Covers high-frequency JDK/Android/Hutool/OkHttp
//  classes used by real-world Legado book sources without bloating
//  LegadoRuleEngine.swift.
//

import Foundation

enum LegadoJavaInteropScript {
    /// Batch A: Crypto (Mac, DESKeySpec, SecretKeyFactory, SecureRandom, KeyFactory,
    /// Signature, X509/PKCS8EncodedKeySpec), BigInteger, ByteBuffer/ByteOrder,
    /// Charset/StandardCharsets, URLDecoder, TextUtils, HexUtil, StringBuilder/Buffer,
    /// Collections (LinkedHashMap, TreeMap, Hashtable, Properties, LinkedList, Vector,
    /// Arrays, UUID), reflect.Array, Byte/Integer.
    /// Combined Batch A + Batch B Java/Rhino interop prelude + Live SwiftSoup bridge.
    static var corePackagesScript: String {
        batchACorePackagesScript
            + "\n"
            + LegadoJavaIOAndNetScript.ioAndNetworkPackagesScript
            + "\n"
            + LegadoJsoupNativeBridge.script
    }

    private static let batchACorePackagesScript: String = #"""
    (function (global) {
      if (typeof Packages !== "object" || Packages === null) return;
      if (Packages.__mtskExtendedCoreInstalled) return;
      Object.defineProperty(Packages, "__mtskExtendedCoreInstalled", {
        value: true,
        enumerable: false,
        configurable: false,
        writable: false
      });

      function ensurePath(path) {
        if (typeof __ensurePackagePath === "function") return __ensurePackagePath(path);
        var parts = String(path || "").split(".");
        var cur = Packages;
        var prefix = "";
        for (var i = 0; i < parts.length; i++) {
          var part = parts[i];
          if (!part) continue;
          prefix = prefix ? prefix + "." + part : part;
          if (!cur[part] || (typeof cur[part] !== "object" && typeof cur[part] !== "function")) {
            cur[part] = { __packageName: prefix };
          }
          cur = cur[part];
        }
        return cur;
      }

      function attachIdentity(target, name) {
        if (typeof __attachLegadoPackageIdentity === "function") {
          return __attachLegadoPackageIdentity(target, name);
        }
        if (target && (typeof target === "object" || typeof target === "function")) {
          Object.defineProperty(target, "__packageName", {
            value: name, enumerable: false, configurable: true, writable: true
          });
        }
        return target;
      }

      function toJavaByte(v) {
        return ((Number(v) || 0) << 24) >> 24;
      }

      function toUnsignedBytes(input, charset) {
        if (input === null || input === undefined) return [];
        if (input.__bytes && Array.isArray(input.__bytes)) {
          return input.__bytes.map(function (b) { return Number(b) & 255; });
        }
        if (typeof input === "string" || input instanceof String) {
          var raw = _nativeStrToBytes(String(input), charsetName(charset));
          return Array.prototype.slice.call(raw).map(function (b) { return Number(b) & 255; });
        }
        if (Array.isArray(input) || (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView && ArrayBuffer.isView(input))) {
          return Array.prototype.slice.call(input).map(function (b) { return Number(b) & 255; });
        }
        return [];
      }

      function toJavaBytes(input, charset) {
        return toUnsignedBytes(input, charset).map(toJavaByte);
      }

      function charsetName(cs) {
        if (cs === undefined || cs === null) return "UTF-8";
        if (typeof cs === "object") {
          if (typeof cs.name === "function") return String(cs.name() || "UTF-8");
          if (typeof cs.name === "string") return cs.name || "UTF-8";
        }
        return String(cs || "UTF-8");
      }

      // ---- java.nio.charset.Charset & StandardCharsets ----
      ensurePath("java.nio.charset");
      function CharsetObject(name) {
        var canonical = String(name || "UTF-8");
        this._name = canonical;
      }
      CharsetObject.prototype.name = function () { return this._name; };
      CharsetObject.prototype.displayName = function () { return this._name; };
      CharsetObject.prototype.toString = function () { return this._name; };
      CharsetObject.prototype.valueOf = function () { return this._name; };

      Packages.java.nio.charset.Charset = attachIdentity({
        forName: function (name) { return new CharsetObject(String(name || "UTF-8")); },
        defaultCharset: function () { return new CharsetObject("UTF-8"); },
        isSupported: function () { return true; }
      }, "java.nio.charset.Charset");

      Packages.java.nio.charset.StandardCharsets = attachIdentity({
        UTF_8: new CharsetObject("UTF-8"),
        ISO_8859_1: new CharsetObject("ISO-8859-1"),
        US_ASCII: new CharsetObject("US-ASCII"),
        UTF_16: new CharsetObject("UTF-16"),
        UTF_16BE: new CharsetObject("UTF-16BE"),
        UTF_16LE: new CharsetObject("UTF-16LE")
      }, "java.nio.charset.StandardCharsets");

      // ---- java.nio.ByteOrder & ByteBuffer ----
      ensurePath("java.nio");
      var BIG_ENDIAN = { toString: function () { return "BIG_ENDIAN"; } };
      var LITTLE_ENDIAN = { toString: function () { return "LITTLE_ENDIAN"; } };
      Packages.java.nio.ByteOrder = attachIdentity({
        BIG_ENDIAN: BIG_ENDIAN,
        LITTLE_ENDIAN: LITTLE_ENDIAN,
        nativeOrder: function () { return LITTLE_ENDIAN; }
      }, "java.nio.ByteOrder");

      function ByteBufferImpl(backing, offset, length) {
        this._buf = backing;
        this._pos = offset || 0;
        this._lim = (length !== undefined) ? (offset + length) : backing.length;
        this._cap = backing.length;
        this._mark = -1;
        this._order = BIG_ENDIAN;
      }
      var BBP = ByteBufferImpl.prototype;
      BBP.order = function (bo) {
        if (arguments.length === 0) return this._order;
        this._order = (bo === LITTLE_ENDIAN || String(bo) === "LITTLE_ENDIAN") ? LITTLE_ENDIAN : BIG_ENDIAN;
        return this;
      };
      BBP.position = function (newPos) {
        if (arguments.length === 0) return this._pos;
        this._pos = Math.max(0, Math.min(this._lim, Number(newPos) | 0));
        return this;
      };
      BBP.limit = function (newLim) {
        if (arguments.length === 0) return this._lim;
        this._lim = Math.max(0, Math.min(this._cap, Number(newLim) | 0));
        if (this._pos > this._lim) this._pos = this._lim;
        return this;
      };
      BBP.capacity = function () { return this._cap; };
      BBP.remaining = function () { return Math.max(0, this._lim - this._pos); };
      BBP.hasRemaining = function () { return this._pos < this._lim; };
      BBP.rewind = function () { this._pos = 0; this._mark = -1; return this; };
      BBP.flip = function () { this._lim = this._pos; this._pos = 0; this._mark = -1; return this; };
      BBP.clear = function () { this._pos = 0; this._lim = this._cap; this._mark = -1; return this; };
      BBP.mark = function () { this._mark = this._pos; return this; };
      BBP.reset = function () { if (this._mark >= 0) this._pos = this._mark; return this; };
      BBP.array = function () { return this._buf; };
      BBP.arrayOffset = function () { return 0; };
      function checkBufferRange(size, offset, length) {
        if (offset < 0 || length < 0 || offset > size || length > size - offset) {
          throw new Error("java.lang.IndexOutOfBoundsException");
        }
      }
      function checkBufferRemaining(buffer, count, writing) {
        if (count > buffer.remaining()) {
          throw new Error(writing ? "java.nio.BufferOverflowException" : "java.nio.BufferUnderflowException");
        }
      }
      BBP.put = function (a, b, c) {
        if (Array.isArray(a) || (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView && ArrayBuffer.isView(a))) {
          var off = arguments.length >= 3 ? (b | 0) : 0;
          var len = arguments.length >= 3 ? (c | 0) : a.length;
          checkBufferRange(a.length, off, len);
          checkBufferRemaining(this, len, true);
          for (var i = 0; i < len; i++) {
            this._buf[this._pos++] = toJavaByte(a[off + i]);
          }
          return this;
        }
        if (a instanceof ByteBufferImpl) {
          if (a === this) throw new Error("java.lang.IllegalArgumentException");
          checkBufferRemaining(this, a.remaining(), true);
          var bytes = a._buf.slice(a._pos, a._lim);
          this.put(bytes);
          a._pos = a._lim;
          return this;
        }
        if (arguments.length >= 2) {
          checkBufferRange(this._lim, a | 0, 1);
          this._buf[a | 0] = toJavaByte(b);
          return this;
        }
        checkBufferRemaining(this, 1, true);
        this._buf[this._pos++] = toJavaByte(a);
        return this;
      };
      BBP.putShort = function (v) {
        checkBufferRemaining(this, 2, true);
        var n = Number(v) & 0xffff;
        if (this._order === LITTLE_ENDIAN) {
          this.put(n & 0xff); this.put((n >>> 8) & 0xff);
        } else {
          this.put((n >>> 8) & 0xff); this.put(n & 0xff);
        }
        return this;
      };
      BBP.putInt = function (v) {
        checkBufferRemaining(this, 4, true);
        var n = Number(v) >>> 0;
        if (this._order === LITTLE_ENDIAN) {
          this.put(n & 0xff); this.put((n >>> 8) & 0xff); this.put((n >>> 16) & 0xff); this.put((n >>> 24) & 0xff);
        } else {
          this.put((n >>> 24) & 0xff); this.put((n >>> 16) & 0xff); this.put((n >>> 8) & 0xff); this.put(n & 0xff);
        }
        return this;
      };
      BBP.putLong = function (v) {
        checkBufferRemaining(this, 8, true);
        var bi = typeof v === "bigint" ? v : BigInt(Math.trunc(Number(v) || 0));
        var bytes = [];
        for (var i = 0; i < 8; i++) {
          bytes.push(Number((bi >> BigInt(i * 8)) & 0xffn));
        }
        if (this._order === BIG_ENDIAN) bytes.reverse();
        for (var j = 0; j < 8; j++) this.put(bytes[j]);
        return this;
      };
      BBP.get = function (a, b, c) {
        if (arguments.length === 0) {
          checkBufferRemaining(this, 1, false);
          return toJavaByte(this._buf[this._pos++]);
        }
        if (typeof a === "number") {
          checkBufferRange(this._lim, a | 0, 1);
          return toJavaByte(this._buf[a | 0]);
        }
        if (Array.isArray(a)) {
          var off = arguments.length >= 3 ? (b | 0) : 0;
          var len = arguments.length >= 3 ? (c | 0) : a.length;
          checkBufferRange(a.length, off, len);
          checkBufferRemaining(this, len, false);
          for (var i = 0; i < len; i++) {
            a[off + i] = toJavaByte(this._buf[this._pos++]);
          }
          return this;
        }
        return 0;
      };
      BBP.getShort = function () {
        checkBufferRemaining(this, 2, false);
        var b0 = this.get() & 0xff, b1 = this.get() & 0xff;
        var val = this._order === LITTLE_ENDIAN ? (b0 | (b1 << 8)) : ((b0 << 8) | b1);
        return (val << 16) >> 16;
      };
      BBP.getInt = function () {
        checkBufferRemaining(this, 4, false);
        var b0 = this.get() & 0xff, b1 = this.get() & 0xff, b2 = this.get() & 0xff, b3 = this.get() & 0xff;
        return this._order === LITTLE_ENDIAN
          ? ((b0 | (b1 << 8) | (b2 << 16) | (b3 << 24)) | 0)
          : (((b0 << 24) | (b1 << 16) | (b2 << 8) | b3) | 0);
      };
      BBP.getLong = function () {
        checkBufferRemaining(this, 8, false);
        var bytes = [];
        for (var i = 0; i < 8; i++) bytes.push(this.get() & 0xff);
        if (this._order === LITTLE_ENDIAN) bytes.reverse();
        var acc = 0n;
        for (var j = 0; j < 8; j++) acc = (acc << 8n) | BigInt(bytes[j]);
        if (acc >= (1n << 63n)) acc -= (1n << 64n);
        return Number(acc);
      };
      Packages.java.nio.ByteBuffer = attachIdentity({
        allocate: function (cap) {
          var n = Math.max(0, Number(cap) | 0);
          var arr = new Array(n);
          for (var i = 0; i < n; i++) arr[i] = 0;
          return new ByteBufferImpl(arr, 0, n);
        },
        allocateDirect: function (cap) { return Packages.java.nio.ByteBuffer.allocate(cap); },
        wrap: function (arr, offset, length) {
          var backing = Array.isArray(arr) ? arr : toJavaBytes(arr);
          var off = arguments.length >= 2 ? (offset | 0) : 0;
          var len = arguments.length >= 3 ? (length | 0) : (backing.length - off);
          checkBufferRange(backing.length, off, len);
          return new ByteBufferImpl(backing, off, len);
        }
      }, "java.nio.ByteBuffer");

      // ---- java.math.BigInteger (backed by JSC BigInt) ----
      ensurePath("java.math");
      function parseBigIntRadix(str, radix) {
        var s = String(str || "0").trim();
        var r = Number(radix) || 10;
        if (r < 2 || r > 36) throw new Error("java.lang.NumberFormatException: radix " + r);
        var neg = false;
        if (s[0] === "-") { neg = true; s = s.slice(1); }
        else if (s[0] === "+") { s = s.slice(1); }
        if (!s.length) throw new Error("java.lang.NumberFormatException: Zero length BigInteger");
        var acc = 0n;
        var br = BigInt(r);
        for (var i = 0; i < s.length; i++) {
          var d = parseInt(s[i], r);
          if (isNaN(d)) throw new Error("java.lang.NumberFormatException: " + str);
          acc = acc * br + BigInt(d);
        }
        return neg ? -acc : acc;
      }

      function bigIntFromSignedBytes(bytes) {
        var u = toUnsignedBytes(bytes);
        if (u.length === 0) throw new Error("java.lang.NumberFormatException: Zero length BigInteger");
        var acc = 0n;
        for (var i = 0; i < u.length; i++) acc = (acc << 8n) | BigInt(u[i]);
        if (u[0] & 0x80) {
          acc -= (1n << BigInt(u.length * 8));
        }
        return acc;
      }

      function bigIntFromMagnitude(signum, mag) {
        var s = Number(signum) | 0;
        if (s === 0) return 0n;
        var u = toUnsignedBytes(mag);
        var acc = 0n;
        for (var i = 0; i < u.length; i++) acc = (acc << 8n) | BigInt(u[i]);
        return s < 0 ? -acc : acc;
      }

      function bigIntToSignedBytes(val) {
        if (val === 0n) return [0];
        var neg = val < 0n;
        var v = val;
        var out = [];
        while (true) {
          var b = Number(v & 0xffn);
          out.push(toJavaByte(b));
          v >>= 8n;
          if (!neg && v === 0n) {
            if (b & 0x80) out.push(0);
            break;
          }
          if (neg && v === -1n) {
            if (!(b & 0x80)) out.push(-1);
            break;
          }
        }
        out.reverse();
        return out;
      }

      function bigIntModPow(base, exp, mod) {
        if (mod <= 0n) throw new Error("java.lang.ArithmeticException: BigInteger: modulus not positive");
        if (exp < 0n) {
          base = bigIntModInverse(base, mod);
          exp = -exp;
        }
        var result = 1n % mod;
        var b = ((base % mod) + mod) % mod;
        var e = exp;
        while (e > 0n) {
          if (e & 1n) result = (result * b) % mod;
          e >>= 1n;
          b = (b * b) % mod;
        }
        return result;
      }

      function bigIntGcd(a, b) {
        a = a < 0n ? -a : a;
        b = b < 0n ? -b : b;
        while (b !== 0n) { var t = a % b; a = b; b = t; }
        return a;
      }

      function bigIntModInverse(a, m) {
        if (m <= 0n) throw new Error("java.lang.ArithmeticException: modulus not positive");
        var m0 = m, x0 = 0n, x1 = 1n;
        var aa = ((a % m) + m) % m;
        var mm = m;
        while (aa > 1n) {
          if (mm === 0n) throw new Error("java.lang.ArithmeticException: BigInteger not invertible");
          var q = aa / mm;
          var t = mm; mm = aa % mm; aa = t;
          t = x0; x0 = x1 - q * x0; x1 = t;
        }
        if (aa !== 1n) throw new Error("java.lang.ArithmeticException: BigInteger not invertible");
        return x1 < 0n ? x1 + m0 : x1;
      }

      function BigIntegerCtor(a, b) {
        if (!(this instanceof BigIntegerCtor)) {
          return arguments.length >= 2 ? new BigIntegerCtor(a, b) : new BigIntegerCtor(a);
        }
        if (typeof a === "bigint") {
          this._v = a;
        } else if (a instanceof BigIntegerCtor) {
          this._v = a._v;
        } else if (typeof a === "number" && arguments.length >= 2 && (Array.isArray(b) || (b && b.length !== undefined))) {
          this._v = bigIntFromMagnitude(a, b);
        } else if (typeof a === "number" && arguments.length >= 2 && b && typeof b.nextBytes === "function") {
          var bits = Math.max(0, a | 0);
          var byteLen = Math.ceil(bits / 8);
          var buf = new Array(byteLen);
          b.nextBytes(buf);
          var excess = byteLen * 8 - bits;
          if (byteLen > 0 && excess > 0) buf[0] = (buf[0] & (0xff >>> excess));
          this._v = bigIntFromMagnitude(1, buf);
        } else if (Array.isArray(a) || (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView && ArrayBuffer.isView(a))) {
          this._v = bigIntFromSignedBytes(a);
        } else {
          this._v = parseBigIntRadix(a, arguments.length >= 2 ? b : 10);
        }
      }
      function asBI(x) { return x instanceof BigIntegerCtor ? x._v : (typeof x === "bigint" ? x : BigInt(String(x || "0"))); }
      var BIP = BigIntegerCtor.prototype;
      BIP.toString = function (radix) { return this._v.toString(radix ? Number(radix) : 10); };
      BIP.valueOf = function () { return this._v.toString(10); };
      BIP.toByteArray = function () { return bigIntToSignedBytes(this._v); };
      BIP.add = function (o) { return new BigIntegerCtor(this._v + asBI(o)); };
      BIP.subtract = function (o) { return new BigIntegerCtor(this._v - asBI(o)); };
      BIP.multiply = function (o) { return new BigIntegerCtor(this._v * asBI(o)); };
      BIP.divide = function (o) { return new BigIntegerCtor(this._v / asBI(o)); };
      BIP.remainder = function (o) { return new BigIntegerCtor(this._v % asBI(o)); };
      BIP.mod = function (m) {
        var mv = asBI(m);
        if (mv <= 0n) throw new Error("java.lang.ArithmeticException: modulus not positive");
        return new BigIntegerCtor(((this._v % mv) + mv) % mv);
      };
      BIP.pow = function (e) { return new BigIntegerCtor(this._v ** BigInt(Number(e) | 0)); };
      BIP.modPow = function (e, m) { return new BigIntegerCtor(bigIntModPow(this._v, asBI(e), asBI(m))); };
      BIP.modInverse = function (m) { return new BigIntegerCtor(bigIntModInverse(this._v, asBI(m))); };
      BIP.gcd = function (o) { return new BigIntegerCtor(bigIntGcd(this._v, asBI(o))); };
      BIP.and = function (o) { return new BigIntegerCtor(this._v & asBI(o)); };
      BIP.or = function (o) { return new BigIntegerCtor(this._v | asBI(o)); };
      BIP.xor = function (o) { return new BigIntegerCtor(this._v ^ asBI(o)); };
      BIP.not = function () { return new BigIntegerCtor(~this._v); };
      BIP.shiftLeft = function (n) {
        var s = BigInt(Number(n) | 0);
        return new BigIntegerCtor(s >= 0n ? (this._v << s) : (this._v >> -s));
      };
      BIP.shiftRight = function (n) {
        var s = BigInt(Number(n) | 0);
        return new BigIntegerCtor(s >= 0n ? (this._v >> s) : (this._v << -s));
      };
      BIP.abs = function () { return new BigIntegerCtor(this._v < 0n ? -this._v : this._v); };
      BIP.negate = function () { return new BigIntegerCtor(-this._v); };
      BIP.signum = function () { return this._v < 0n ? -1 : (this._v > 0n ? 1 : 0); };
      BIP.compareTo = function (o) { var ov = asBI(o); return this._v < ov ? -1 : (this._v > ov ? 1 : 0); };
      BIP.equals = function (o) { return o instanceof BigIntegerCtor && this._v === o._v; };
      BIP.bitLength = function () {
        var v = this._v < 0n ? (~this._v) : this._v;
        return v === 0n ? 0 : v.toString(2).length;
      };
      BIP.intValue = function () { return Number(this._v & 0xffffffffn) | 0; };
      BIP.longValue = function () { return Number(BigInt.asIntN(64, this._v)); };
      BigIntegerCtor.valueOf = function (n) { return new BigIntegerCtor(BigInt(Math.trunc(Number(n) || 0))); };
      BigIntegerCtor.ZERO = new BigIntegerCtor(0n);
      BigIntegerCtor.ONE = new BigIntegerCtor(1n);
      BigIntegerCtor.TWO = new BigIntegerCtor(2n);
      BigIntegerCtor.TEN = new BigIntegerCtor(10n);
      Packages.java.math.BigInteger = attachIdentity(BigIntegerCtor, "java.math.BigInteger");

      // ---- javax.crypto.Cipher (upgrade with ENCRYPT_MODE, update(), AES-GCM encrypt, and RSA) ----
      Packages.javax.crypto.Cipher = attachIdentity({
        ENCRYPT_MODE: 1,
        DECRYPT_MODE: 2,
        getInstance: function (transformation) {
          var trans = String(transformation || "AES/CBC/PKCS5Padding");
          var upper = trans.trim().toUpperCase();
          var isGCM = upper === "AES/GCM/NOPADDING";
          var isRSA = upper === "RSA" || upper.indexOf("RSA/") === 0;
          var _mode = 2;
          var _key = null;
          var _keyObj = null;
          var _iv = [];
          var _buf = [];
          return {
            getAlgorithm: function () { return trans; },
            init: function (mode, keySpec, ivSpec) {
              _mode = Number(mode) === 1 ? 1 : 2;
              _keyObj = keySpec;
              _buf = [];
              if (isRSA) {
                _key = keySpec && typeof keySpec.getEncoded === "function"
                  ? toUnsignedBytes(keySpec.getEncoded())
                  : (keySpec && keySpec.bytes ? toUnsignedBytes(keySpec.bytes) : toUnsignedBytes(keySpec));
                return this;
              }
              _key = keySpec && keySpec.__legadoSecretKey
                ? keySpec.bytes
                : (keySpec && typeof keySpec.getEncoded === "function" ? keySpec.getEncoded() : (Array.isArray(keySpec) ? keySpec : null));
              if (isGCM) {
                if (!ivSpec || !ivSpec.__legadoGcmSpec || ivSpec.tagLength !== 128) {
                  throw new Error("Unsupported AES-GCM mode or tag length");
                }
                _iv = ivSpec.bytes;
                return this;
              }
              _iv = ivSpec && ivSpec.__legadoIvSpec ? ivSpec.bytes : (Array.isArray(ivSpec) ? ivSpec : []);
              return this;
            },
            update: function (input, offset, len) {
              if (input === undefined || input === null) return [];
              var u = toUnsignedBytes(input);
              var hasSlice = (offset !== undefined && len !== undefined);
              var start = hasSlice ? (offset | 0) : 0;
              var count = hasSlice ? (len | 0) : (u.length - start);
              for (var i = 0; i < count && (start + i) < u.length; i++) _buf.push(u[start + i]);
              return [];
            },
            doFinal: function (inputBytes, offset, len) {
              if (inputBytes !== undefined && inputBytes !== null) {
                if (offset !== undefined && len !== undefined) {
                  this.update(inputBytes, offset, len);
                } else {
                  this.update(inputBytes);
                }
              }
              var payload = _buf;
              _buf = [];
              if (!_key) return [];
              if (isRSA) {
                var usePublic = Boolean(_keyObj && _keyObj.__legadoPublicKey);
                var rsaOut = _nativeRsaCryptBytes(payload, _key, trans, _mode === 1, usePublic);
                if (rsaOut === undefined) throw new Error("javax.crypto.BadPaddingException: RSA operation failed");
                return rsaOut;
              }
              var output = _mode === 1
                ? _nativeSymmetricEncryptBytes(payload, trans, _key, _iv)
                : _nativeSymmetricDecryptBytes(payload, trans, _key, _iv);
              if (isGCM && output === undefined) throw new Error("javax.crypto.AEADBadTagException");
              return output === undefined ? [] : output;
            }
          };
        }
      }, "javax.crypto.Cipher");

      // ---- javax.crypto.Mac, DESKeySpec, SecretKeyFactory ----
      ensurePath("javax.crypto");
      ensurePath("javax.crypto.spec");

      Packages.javax.crypto.spec.DESKeySpec = attachIdentity(function (keyBytes, offset) {
        var raw = toUnsignedBytes(keyBytes);
        var off = Number(offset) || 0;
        if (raw.length - off < 8) {
          throw new Error("java.security.InvalidKeyException: Wrong key size");
        }
        var slice = raw.slice(off, off + 8).map(toJavaByte);
        return {
          __legadoDESKeySpec: true,
          bytes: slice,
          getKey: function () { return slice.slice(); }
        };
      }, "javax.crypto.spec.DESKeySpec");

      Packages.javax.crypto.SecretKeyFactory = attachIdentity({
        getInstance: function (algorithm) {
          var algo = String(algorithm || "DES").trim();
          return {
            getAlgorithm: function () { return algo; },
            generateSecret: function (spec) {
              if (!spec) throw new Error("java.security.spec.InvalidKeySpecException: null keySpec");
              var bytes = typeof spec.getKey === "function" ? spec.getKey() : (spec.bytes || []);
              return {
                __legadoSecretKey: true,
                bytes: toJavaBytes(bytes),
                algorithm: algo,
                getEncoded: function () { return toJavaBytes(bytes); },
                getAlgorithm: function () { return algo; }
              };
            }
          };
        }
      }, "javax.crypto.SecretKeyFactory");

      Packages.javax.crypto.Mac = attachIdentity({
        getInstance: function (algorithm) {
          var algo = String(algorithm == null ? "" : algorithm).trim();
          if (!_nativeSupportsHmac(algo)) {
            throw new Error("java.security.NoSuchAlgorithmException: " + algo);
          }
          var keyBytes = null;
          var chunks = [];
          return {
            getAlgorithm: function () { return algo; },
            init: function (key) {
              if (!key) throw new Error("java.security.InvalidKeyException: null key");
              var rawKey = typeof key.getEncoded === "function" ? key.getEncoded() : (key.bytes !== undefined ? key.bytes : key);
              keyBytes = toUnsignedBytes(rawKey);
              chunks = [];
            },
            update: function (input, offset, len) {
              if (typeof input === "number") {
                chunks.push(input & 255);
                return;
              }
              var u = toUnsignedBytes(input);
              var hasSlice = (offset !== undefined && len !== undefined);
              var start = hasSlice ? (offset | 0) : 0;
              var count = hasSlice ? (len | 0) : (u.length - start);
              for (var i = 0; i < count && (start + i) < u.length; i++) {
                chunks.push(u[start + i]);
              }
            },
            reset: function () { chunks = []; },
            doFinal: function (input) {
              if (input !== undefined && input !== null) this.update(input);
              if (keyBytes === null) throw new Error("java.lang.IllegalStateException: MAC not initialized");
              var out = _nativeHmacBytes(chunks, keyBytes, algo);
              chunks = [];
              return out;
            }
          };
        }
      }, "javax.crypto.Mac");

      // ---- java.security: SecureRandom, X509/PKCS8EncodedKeySpec, KeyFactory, Signature ----
      ensurePath("java.security");
      ensurePath("java.security.spec");

      Packages.java.security.SecureRandom = attachIdentity(function () {
        return {
          nextBytes: function (buf) {
            if (!Array.isArray(buf)) return;
            var rand = _nativeSecureRandomBytes(buf.length);
            for (var i = 0; i < buf.length && i < rand.length; i++) buf[i] = rand[i];
          },
          nextInt: function (bound) {
            var r = _nativeSecureRandomBytes(4);
            var u = (((r[0] & 255) << 24) | ((r[1] & 255) << 16) | ((r[2] & 255) << 8) | (r[3] & 255)) >>> 0;
            if (arguments.length === 0) return u | 0;
            var b = Number(bound) | 0;
            if (b <= 0) throw new Error("java.lang.IllegalArgumentException: bound must be positive");
            return u % b;
          }
        };
      }, "java.security.SecureRandom");

      Packages.java.security.spec.X509EncodedKeySpec = attachIdentity(function (encodedKey) {
        var bytes = toJavaBytes(encodedKey);
        return {
          __legadoKeySpec: "X509",
          bytes: bytes,
          getEncoded: function () { return bytes.slice(); },
          getFormat: function () { return "X.509"; }
        };
      }, "java.security.spec.X509EncodedKeySpec");

      Packages.java.security.spec.PKCS8EncodedKeySpec = attachIdentity(function (encodedKey) {
        var bytes = toJavaBytes(encodedKey);
        return {
          __legadoKeySpec: "PKCS8",
          bytes: bytes,
          getEncoded: function () { return bytes.slice(); },
          getFormat: function () { return "PKCS#8"; }
        };
      }, "java.security.spec.PKCS8EncodedKeySpec");

      Packages.java.security.KeyFactory = attachIdentity({
        getInstance: function (algorithm) {
          var algo = String(algorithm || "RSA").trim();
          return {
            getAlgorithm: function () { return algo; },
            generatePublic: function (spec) {
              var bytes = spec && typeof spec.getEncoded === "function" ? spec.getEncoded() : toJavaBytes(spec && spec.bytes);
              return {
                __legadoPublicKey: true,
                algorithm: algo,
                bytes: bytes,
                getEncoded: function () { return bytes.slice(); },
                getAlgorithm: function () { return algo; },
                getFormat: function () { return "X.509"; }
              };
            },
            generatePrivate: function (spec) {
              var bytes = spec && typeof spec.getEncoded === "function" ? spec.getEncoded() : toJavaBytes(spec && spec.bytes);
              return {
                __legadoPrivateKey: true,
                algorithm: algo,
                bytes: bytes,
                getEncoded: function () { return bytes.slice(); },
                getAlgorithm: function () { return algo; },
                getFormat: function () { return "PKCS#8"; }
              };
            }
          };
        }
      }, "java.security.KeyFactory");

      Packages.java.security.Signature = attachIdentity({
        getInstance: function (algorithm) {
          var algo = String(algorithm || "SHA256withRSA").trim();
          var keyObj = null;
          var chunks = [];
          return {
            initSign: function (privateKey) { keyObj = privateKey; chunks = []; },
            initVerify: function (publicKey) { keyObj = publicKey; chunks = []; },
            update: function (input, offset, len) {
              if (typeof input === "number") { chunks.push(input & 255); return; }
              var u = toUnsignedBytes(input);
              var hasSlice = (offset !== undefined && len !== undefined);
              var start = hasSlice ? (offset | 0) : 0;
              var count = hasSlice ? (len | 0) : (u.length - start);
              for (var i = 0; i < count && (start + i) < u.length; i++) chunks.push(u[start + i]);
            },
            sign: function () {
              if (!keyObj) throw new Error("java.security.SignatureException: not initialized for sign");
              var keyBytes = typeof keyObj.getEncoded === "function" ? keyObj.getEncoded() : toUnsignedBytes(keyObj.bytes);
              var out = _nativeRsaSignBytes(chunks, toUnsignedBytes(keyBytes), algo);
              chunks = [];
              return out;
            },
            verify: function (sigBytes) {
              if (!keyObj) throw new Error("java.security.SignatureException: not initialized for verify");
              var keyBytes = typeof keyObj.getEncoded === "function" ? keyObj.getEncoded() : toUnsignedBytes(keyObj.bytes);
              var ok = _nativeRsaVerifyBytes(chunks, toUnsignedBytes(sigBytes), toUnsignedBytes(keyBytes), algo);
              chunks = [];
              return Boolean(ok);
            }
          };
        }
      }, "java.security.Signature");

      // ---- java.net.URLDecoder ----
      ensurePath("java.net");
      Packages.java.net.URLDecoder = attachIdentity({
        decode: function (value, charset) {
          return _nativeURLDecode(String(value === undefined || value === null ? "" : value), charsetName(charset));
        }
      }, "java.net.URLDecoder");

      // ---- android.text.TextUtils ----
      ensurePath("android.text");
      Packages.android.text.TextUtils = attachIdentity({
        isEmpty: function (str) { return str === undefined || str === null || String(str).length === 0; },
        equals: function (a, b) {
          if (a === b) return true;
          if (a === null || a === undefined || b === null || b === undefined) return false;
          return String(a) === String(b);
        },
        join: function (delimiter, tokens) {
          var sep = String(delimiter === undefined || delimiter === null ? "" : delimiter);
          if (!tokens) return "";
          return Array.prototype.slice.call(tokens).map(function (t) { return String(t); }).join(sep);
        },
        htmlEncode: function (s) {
          return String(s === undefined || s === null ? "" : s)
            .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
            .replace(/"/g, "&quot;").replace(/'/g, "&#39;");
        }
      }, "android.text.TextUtils");

      // ---- cn.hutool.core.util.HexUtil ----
      ensurePath("cn.hutool.core.util");
      Packages.cn.hutool.core.util.HexUtil = attachIdentity({
        encodeHexStr: function (data, toLowerCaseOrCharset) {
          var isLower = (typeof toLowerCaseOrCharset === "boolean") ? toLowerCaseOrCharset : true;
          var cs = (typeof toLowerCaseOrCharset === "string") ? toLowerCaseOrCharset : "UTF-8";
          var bytes = toUnsignedBytes(data, cs);
          var hex = "";
          for (var i = 0; i < bytes.length; i++) {
            var h = bytes[i].toString(16);
            hex += h.length === 1 ? ("0" + h) : h;
          }
          return isLower ? hex : hex.toUpperCase();
        },
        encodeHex: function (data, toLowerCase) {
          return Packages.cn.hutool.core.util.HexUtil.encodeHexStr(data, toLowerCase).split("");
        },
        decodeHex: function (hexStr) {
          var clean = String(hexStr === undefined || hexStr === null ? "" : hexStr).replace(/\s+/g, "");
          if (clean.length % 2 !== 0) throw new Error("Odd number of characters in hex string");
          var out = [];
          for (var i = 0; i < clean.length; i += 2) {
            out.push(toJavaByte(parseInt(clean.slice(i, i + 2), 16)));
          }
          return out;
        },
        decodeHexStr: function (hexStr, charset) {
          var bytes = Packages.cn.hutool.core.util.HexUtil.decodeHex(hexStr);
          return _nativeBytesToStr(bytes, charsetName(charset));
        },
        toHex: function (val) { return (Number(val) >>> 0).toString(16); }
      }, "cn.hutool.core.util.HexUtil");

      // ---- java.lang.StringBuilder / StringBuffer / Byte / Integer / reflect.Array ----
      ensurePath("java.lang");
      ensurePath("java.lang.reflect");
      function StringBuilderCtor(initial) {
        if (!(this instanceof StringBuilderCtor)) return new StringBuilderCtor(initial);
        this._s = (typeof initial === "string" || initial instanceof String) ? String(initial) : "";
      }
      var SBP = StringBuilderCtor.prototype;
      SBP.append = function (v) { this._s += (v === null ? "null" : (v === undefined ? "" : String(v))); return this; };
      SBP.insert = function (offset, v) {
        var o = Math.max(0, Math.min(this._s.length, Number(offset) | 0));
        this._s = this._s.slice(0, o) + String(v) + this._s.slice(o);
        return this;
      };
      SBP.delete = function (start, end) {
        var s = Math.max(0, Number(start) | 0);
        var e = Math.max(s, Math.min(this._s.length, Number(end) | 0));
        this._s = this._s.slice(0, s) + this._s.slice(e);
        return this;
      };
      SBP.deleteCharAt = function (idx) { return this.delete(idx, (idx | 0) + 1); };
      SBP.replace = function (start, end, str) {
        var s = Math.max(0, Number(start) | 0);
        var e = Math.max(s, Math.min(this._s.length, Number(end) | 0));
        this._s = this._s.slice(0, s) + String(str) + this._s.slice(e);
        return this;
      };
      SBP.reverse = function () { this._s = Array.from(this._s).reverse().join(""); return this; };
      SBP.substring = function (start, end) {
        return arguments.length >= 2 ? this._s.slice(start | 0, end | 0) : this._s.slice(start | 0);
      };
      SBP.charAt = function (i) { return this._s.charAt(i | 0); };
      SBP.indexOf = function (sub, from) { return this._s.indexOf(String(sub), from | 0); };
      SBP.length = function () { return this._s.length; };
      SBP.setLength = function (n) {
        var len = Math.max(0, Number(n) | 0);
        if (len < this._s.length) this._s = this._s.slice(0, len);
        else while (this._s.length < len) this._s += "\u0000";
      };
      SBP.toString = function () { return this._s; };
      SBP.valueOf = function () { return this._s; };

      Packages.java.lang.StringBuilder = attachIdentity(StringBuilderCtor, "java.lang.StringBuilder");
      Packages.java.lang.StringBuffer = attachIdentity(StringBuilderCtor, "java.lang.StringBuffer");

      Packages.java.lang.Byte = attachIdentity({
        TYPE: "byte",
        MIN_VALUE: -128,
        MAX_VALUE: 127,
        parseByte: function (s, radix) { return toJavaByte(parseInt(String(s), radix || 10)); },
        valueOf: function (v) { return toJavaByte(v); }
      }, "java.lang.Byte");

      Packages.java.lang.Integer = attachIdentity({
        TYPE: "int",
        MIN_VALUE: -2147483648,
        MAX_VALUE: 2147483647,
        parseInt: function (s, radix) {
          var n = parseInt(String(s).trim(), radix || 10);
          if (isNaN(n)) throw new Error("java.lang.NumberFormatException: " + s);
          return n | 0;
        },
        valueOf: function (v, radix) {
          return typeof v === "number" ? (v | 0) : Packages.java.lang.Integer.parseInt(v, radix);
        },
        toHexString: function (n) { return (Number(n) >>> 0).toString(16); },
        toBinaryString: function (n) { return (Number(n) >>> 0).toString(2); },
        toString: function (n, radix) { return (Number(n) | 0).toString(radix || 10); }
      }, "java.lang.Integer");

      Packages.java.lang.reflect.Array = attachIdentity({
        newInstance: function (componentType, length) {
          var n = Math.max(0, Number(length) | 0);
          var fill = (componentType === "byte" || componentType === "int" || componentType === Packages.java.lang.Byte.TYPE) ? 0 : null;
          var arr = new Array(n);
          for (var i = 0; i < n; i++) arr[i] = fill;
          return arr;
        },
        getLength: function (arr) { return arr ? arr.length : 0; }
      }, "java.lang.reflect.Array");

      // ---- java.util: LinkedHashMap, TreeMap, Hashtable, Properties, LinkedList, Vector, Arrays, UUID ----
      ensurePath("java.util");
      var BaseHashMap = Packages.java.util.HashMap;
      if (typeof BaseHashMap === "function") {
        Packages.java.util.LinkedHashMap = attachIdentity(function (initial) { return new BaseHashMap(initial); }, "java.util.LinkedHashMap");
        Packages.java.util.TreeMap = attachIdentity(function (initial) { return new BaseHashMap(initial); }, "java.util.TreeMap");
        Packages.java.util.Hashtable = attachIdentity(function (initial) { return new BaseHashMap(initial); }, "java.util.Hashtable");
        Packages.java.util.Properties = attachIdentity(function (defaults) {
          var map = new BaseHashMap(defaults);
          Object.defineProperty(map, "getProperty", {
            value: function (k, defVal) {
              var v = map.get(k);
              return (v === null || v === undefined) ? (defVal === undefined ? null : String(defVal)) : String(v);
            },
            enumerable: false, configurable: true, writable: true
          });
          Object.defineProperty(map, "setProperty", {
            value: function (k, v) { return map.put(String(k), String(v)); },
            enumerable: false, configurable: true, writable: true
          });
          Object.defineProperty(map, "compute", {
            value: function (k, fn) {
              var keyStr = String(k);
              var oldVal = map.get(keyStr);
              var nextVal = typeof fn === "function" ? fn(keyStr, oldVal) : null;
              if (nextVal === null || nextVal === undefined) { map.remove(keyStr); return null; }
              map.put(keyStr, nextVal);
              return nextVal;
            },
            enumerable: false, configurable: true, writable: true
          });
          return map;
        }, "java.util.Properties");
      }

      // Preserve a source's coordination state across evaluations.
      if (Packages.java.lang.System && typeof Packages.java.lang.System.getProperties !== "function") {
        function decodeProperty(value) { return value == null ? null : JSON.parse(String(value)); }
        function encodeProperty(value) {
          if (value == null) return null;
          var encoded = JSON.stringify(value);
          if (typeof encoded !== "string") throw new Error("java.lang.IllegalArgumentException: property value must be JSON");
          return encoded;
        }
        function writeProperty(key, value, expected, conditional) {
          var write = _nativeSourcePropertyWrite(key, encodeProperty(value), expected, conditional);
          if (write.status < 0) throw new Error("java.lang.IllegalStateException: source property store is full");
          return write;
        }
        Packages.java.lang.System.getProperties = function () {
          return {
            get: function (k) { return decodeProperty(_nativeSourcePropertyRead(String(k))); },
            getProperty: function (k, defVal) {
              var v = decodeProperty(_nativeSourcePropertyRead(String(k)));
              return (v === null || v === undefined) ? (defVal === undefined ? null : String(defVal)) : String(v);
            },
            put: function (k, v) { return decodeProperty(writeProperty(String(k), v, null, false).previous); },
            setProperty: function (k, v) { return decodeProperty(writeProperty(String(k), String(v), null, false).previous); },
            remove: function (k) { return decodeProperty(writeProperty(String(k), null, null, false).previous); },
            containsKey: function (k) {
              return _nativeSourcePropertyRead(String(k)) != null;
            },
            compute: function (k, fn) {
              if (typeof fn !== "function") throw new Error("java.lang.NullPointerException: remapping function");
              var keyStr = String(k);
              // JavaScript callbacks run outside the native lock. Retry if a
              // concurrent writer changes the snapshot before publication.
              for (var attempt = 0; attempt < 128; attempt++) {
                var previous = _nativeSourcePropertyRead(keyStr);
                var nextVal = fn(keyStr, decodeProperty(previous));
                if (writeProperty(keyStr, nextVal, previous, true).status === 1) return nextVal == null ? null : nextVal;
              }
              throw new Error("java.util.ConcurrentModificationException: source property changed repeatedly");
            }
          };
        };
        Packages.java.lang.System.getProperty = function (k, defVal) {
          return Packages.java.lang.System.getProperties().getProperty(k, defVal);
        };
        Packages.java.lang.System.setProperty = function (k, v) {
          return Packages.java.lang.System.getProperties().setProperty(k, v);
        };
      }

      var BaseArrayList = attachIdentity(function (initial) {
        var list = __wrapJavaList([]);
        list.addAll(initial);
        return list;
      }, "java.util.ArrayList");
      Packages.java.util.ArrayList = BaseArrayList;
      Packages.java.util.LinkedList = attachIdentity(function (initial) { return new BaseArrayList(initial); }, "java.util.LinkedList");
      Packages.java.util.Vector = attachIdentity(function (initial) { return new BaseArrayList(initial); }, "java.util.Vector");

      Packages.java.util.Arrays = attachIdentity({
        copyOfRange: function (original, from, to) {
          var arr = Array.prototype.slice.call(original || []);
          var f = Math.max(0, from | 0);
          var t = Math.max(f, to | 0);
          var out = arr.slice(f, t);
          while (out.length < (t - f)) out.push(0);
          return out;
        },
        copyOf: function (original, newLength) {
          return Packages.java.util.Arrays.copyOfRange(original, 0, newLength);
        },
        asList: function () {
          return (arguments.length === 1 && Array.isArray(arguments[0]))
            ? arguments[0].slice()
            : Array.prototype.slice.call(arguments);
        },
        equals: function (a, b) {
          if (a === b) return true;
          if (!a || !b || a.length !== b.length) return false;
          for (var i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
          return true;
        },
        fill: function (arr, val) {
          if (!arr) return;
          for (var i = 0; i < arr.length; i++) arr[i] = val;
        },
        toString: function (arr) {
          return arr ? ("[" + Array.prototype.slice.call(arr).join(", ") + "]") : "null";
        }
      }, "java.util.Arrays");

      Packages.java.util.UUID = attachIdentity({
        randomUUID: function () {
          var r = _nativeSecureRandomBytes(16).map(function (b) { return b & 255; });
          r[6] = (r[6] & 0x0f) | 0x40;
          r[8] = (r[8] & 0x3f) | 0x80;
          var h = r.map(function (b) { return (b < 16 ? "0" : "") + b.toString(16); }).join("");
          var text = h.slice(0, 8) + "-" + h.slice(8, 12) + "-" + h.slice(12, 16) + "-" + h.slice(16, 20) + "-" + h.slice(20, 32);
          return {
            toString: function () { return text; },
            valueOf: function () { return text; }
          };
        }
      }, "java.util.UUID");
    })(typeof globalThis !== "undefined" ? globalThis : this);
    """#
}
