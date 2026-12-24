//
//  LegadoJavaIOAndNetScript.swift
//  mtsk
//
//  Batch B Java/Rhino Packages.* shims:
//  - java.io byte & character streams (ByteArrayInputStream/OutputStream,
//    DataOutputStream, BufferedOutputStream, InputStreamReader, StringReader,
//    BufferedReader, OutputStreamWriter, BufferedWriter)
//  - java.util.zip (Inflater, InflaterInputStream, Deflater, DeflaterOutputStream,
//    GZIPInputStream, GZIPOutputStream)
//  - java.net.HttpURLConnection & javax.net.ssl.HttpsURLConnection + URL.openConnection()
//  - okhttp3.HttpUrl & okhttp3.Headers
//  - android.webkit.CookieManager
//

import Foundation

enum LegadoJavaIOAndNetScript {
    static let ioAndNetworkPackagesScript: String = #"""
    (function (global) {
      if (typeof Packages !== "object" || Packages === null) return;
      if (Packages.__mtskExtendedIOAndNetInstalled) return;
      Object.defineProperty(Packages, "__mtskExtendedIOAndNetInstalled", {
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
        return target;
      }

      function toJavaByte(v) {
        return ((Number(v) || 0) << 24) >> 24;
      }

      function charsetName(cs) {
        if (cs === undefined || cs === null) return "UTF-8";
        if (typeof cs === "object") {
          if (typeof cs.name === "function") return String(cs.name() || "UTF-8");
          if (typeof cs.name === "string") return cs.name || "UTF-8";
        }
        return String(cs || "UTF-8");
      }

      function toUnsignedBytes(input, cs) {
        if (input === null || input === undefined) return [];
        if (typeof input === "string" || input instanceof String) {
          var raw = _nativeStrToBytes(String(input), charsetName(cs));
          return Array.prototype.slice.call(raw).map(function (b) { return Number(b) & 255; });
        }
        if (Array.isArray(input) || (typeof ArrayBuffer !== "undefined" && ArrayBuffer.isView && ArrayBuffer.isView(input))) {
          return Array.prototype.slice.call(input).map(function (b) { return Number(b) & 255; });
        }
        return [];
      }

      function readAllStreamBytes(stream) {
        if (!stream) return [];
        if (typeof stream._drainRemainingUnsigned === "function") {
          return stream._drainRemainingUnsigned();
        }
        var out = [];
        if (typeof stream.read === "function") {
          var buf = new Array(4096);
          while (true) {
            var n = stream.read(buf, 0, buf.length);
            if (typeof n !== "number" || n <= 0) break;
            for (var i = 0; i < n; i++) out.push(buf[i] & 255);
          }
        }
        return out;
      }

      // ---- java.io: byte streams ----
      ensurePath("java.io");

      function ByteArrayInputStream(bytes, offset, length) {
        if (!(this instanceof ByteArrayInputStream)) {
          return new ByteArrayInputStream(bytes, offset, length);
        }
        var u = toUnsignedBytes(bytes);
        var start = arguments.length >= 2 ? Math.max(0, offset | 0) : 0;
        var count = arguments.length >= 3 ? Math.max(0, length | 0) : (u.length - start);
        this._buf = u;
        this._pos = start;
        this._mark = start;
        this._count = Math.min(u.length, start + count);
      }
      var BAISP = ByteArrayInputStream.prototype;
      BAISP._drainRemainingUnsigned = function () {
        var rest = this._buf.slice(this._pos, this._count);
        this._pos = this._count;
        return rest;
      };
      BAISP.available = function () { return Math.max(0, this._count - this._pos); };
      BAISP.mark = function () { this._mark = this._pos; };
      BAISP.reset = function () { this._pos = this._mark; };
      BAISP.skip = function (n) {
        var k = Math.max(0, Math.min(this._count - this._pos, Number(n) | 0));
        this._pos += k;
        return k;
      };
      BAISP.read = function (buf, offset, len) {
        if (arguments.length === 0) {
          return this._pos < this._count ? (this._buf[this._pos++] & 255) : -1;
        }
        if (this._pos >= this._count) return -1;
        var hasSlice = (offset !== undefined && len !== undefined);
        var off = hasSlice ? (offset | 0) : 0;
        var want = hasSlice ? (len | 0) : (buf ? buf.length : 0);
        if (want <= 0) return 0;
        var avail = Math.min(want, this._count - this._pos);
        for (var i = 0; i < avail; i++) {
          buf[off + i] = toJavaByte(this._buf[this._pos++]);
        }
        return avail;
      };
      BAISP.readAllBytes = function () {
        return this._drainRemainingUnsigned().map(toJavaByte);
      };
      BAISP.close = function () {};

      function ByteArrayOutputStream() {
        if (!(this instanceof ByteArrayOutputStream)) return new ByteArrayOutputStream();
        this._buf = [];
      }
      var BAOSP = ByteArrayOutputStream.prototype;
      BAOSP.write = function (a, offset, len) {
        if (typeof a === "number") {
          this._buf.push(a & 255);
          return;
        }
        var u = toUnsignedBytes(a);
        var hasSlice = (offset !== undefined && len !== undefined);
        var off = hasSlice ? (offset | 0) : 0;
        var count = hasSlice ? (len | 0) : (u.length - off);
        for (var i = 0; i < count && (off + i) < u.length; i++) {
          this._buf.push(u[off + i]);
        }
      };
      BAOSP.size = function () { return this._buf.length; };
      BAOSP.reset = function () { this._buf = []; };
      BAOSP.toByteArray = function () { return this._buf.map(toJavaByte); };
      BAOSP.toString = function (charset) {
        return _nativeBytesToStr(this.toByteArray(), charsetName(charset));
      };
      BAOSP.flush = function () {};
      BAOSP.close = function () {};

      function DataOutputStream(out) {
        if (!(this instanceof DataOutputStream)) return new DataOutputStream(out);
        this._out = out;
        this._written = 0;
      }
      var DOSP = DataOutputStream.prototype;
      DOSP.write = function (a, off, len) {
        if (typeof a === "number") {
          this._out.write(a & 255);
          this._written += 1;
          return;
        }
        var u = toUnsignedBytes(a);
        var hasSlice = (off !== undefined && len !== undefined);
        var start = hasSlice ? (off | 0) : 0;
        var count = hasSlice ? (len | 0) : (u.length - start);
        this._out.write(u, start, count);
        this._written += Math.max(0, count);
      };
      DOSP.writeByte = function (v) { this.write(Number(v) & 255); };
      DOSP.writeBytes = function (s) {
        var str = String(s === undefined || s === null ? "" : s);
        for (var i = 0; i < str.length; i++) this.write(str.charCodeAt(i) & 255);
      };
      DOSP.writeShort = function (v) {
        var n = Number(v) & 0xffff;
        this.write((n >>> 8) & 255);
        this.write(n & 255);
      };
      DOSP.writeInt = function (v) {
        var n = Number(v) >>> 0;
        this.write((n >>> 24) & 255);
        this.write((n >>> 16) & 255);
        this.write((n >>> 8) & 255);
        this.write(n & 255);
      };
      DOSP.writeUTF = function (s) {
        var bytes = toUnsignedBytes(String(s === undefined || s === null ? "" : s), "UTF-8");
        this.writeShort(bytes.length);
        this.write(bytes);
      };
      DOSP.size = function () { return this._written; };
      DOSP.flush = function () { if (this._out && this._out.flush) this._out.flush(); };
      DOSP.close = function () { this.flush(); if (this._out && this._out.close) this._out.close(); };

      function BufferedOutputStream(out) {
        if (!(this instanceof BufferedOutputStream)) return new BufferedOutputStream(out);
        this._out = out;
      }
      BufferedOutputStream.prototype.write = function (a, off, len) {
        if (off !== undefined && len !== undefined) this._out.write(a, off, len);
        else this._out.write(a);
      };
      BufferedOutputStream.prototype.flush = function () { if (this._out && this._out.flush) this._out.flush(); };
      BufferedOutputStream.prototype.close = function () { this.flush(); if (this._out && this._out.close) this._out.close(); };

      // ---- java.io: character streams ----
      function StringReader(str) {
        if (!(this instanceof StringReader)) return new StringReader(str);
        this._s = String(str === undefined || str === null ? "" : str);
        this._pos = 0;
      }
      StringReader.prototype._readAllText = function () {
        var rest = this._s.slice(this._pos);
        this._pos = this._s.length;
        return rest;
      };
      StringReader.prototype.read = function () {
        if (this._pos >= this._s.length) return -1;
        return this._s.charCodeAt(this._pos++);
      };
      StringReader.prototype.close = function () {};

      function InputStreamReader(stream, charset) {
        if (!(this instanceof InputStreamReader)) return new InputStreamReader(stream, charset);
        this._stream = stream;
        this._charset = charsetName(charset);
        this._text = null;
        this._pos = 0;
      }
      InputStreamReader.prototype._ensureText = function () {
        if (this._text !== null) return this._text;
        var bytes = readAllStreamBytes(this._stream).map(toJavaByte);
        this._text = _nativeBytesToStr(bytes, this._charset);
        return this._text;
      };
      InputStreamReader.prototype._readAllText = function () {
        var text = this._ensureText();
        var rest = text.slice(this._pos);
        this._pos = text.length;
        return rest;
      };
      InputStreamReader.prototype.read = function () {
        var text = this._ensureText();
        if (this._pos >= text.length) return -1;
        return text.charCodeAt(this._pos++);
      };
      InputStreamReader.prototype.close = function () {
        if (this._stream && this._stream.close) this._stream.close();
      };

      function BufferedReader(reader) {
        if (!(this instanceof BufferedReader)) return new BufferedReader(reader);
        this._reader = reader;
        this._text = null;
        this._pos = 0;
      }
      BufferedReader.prototype._ensureText = function () {
        if (this._text !== null) return this._text;
        if (this._reader && typeof this._reader._readAllText === "function") {
          this._text = this._reader._readAllText();
        } else {
          this._text = "";
        }
        return this._text;
      };
      BufferedReader.prototype.readLine = function () {
        var text = this._ensureText();
        if (this._pos >= text.length) return null;
        var start = this._pos;
        while (this._pos < text.length) {
          var ch = text.charCodeAt(this._pos);
          if (ch === 10 || ch === 13) {
            var line = text.slice(start, this._pos);
            this._pos += 1;
            if (ch === 13 && this._pos < text.length && text.charCodeAt(this._pos) === 10) {
              this._pos += 1;
            }
            return line;
          }
          this._pos += 1;
        }
        return text.slice(start);
      };
      BufferedReader.prototype.read = function () {
        var text = this._ensureText();
        if (this._pos >= text.length) return -1;
        return text.charCodeAt(this._pos++);
      };
      BufferedReader.prototype.close = function () {
        if (this._reader && this._reader.close) this._reader.close();
      };

      function OutputStreamWriter(stream, charset) {
        if (!(this instanceof OutputStreamWriter)) return new OutputStreamWriter(stream, charset);
        this._stream = stream;
        this._charset = charsetName(charset);
      }
      OutputStreamWriter.prototype.write = function (str, off, len) {
        var s = String(str === undefined || str === null ? "" : str);
        if (off !== undefined && len !== undefined) s = s.slice(off | 0, (off | 0) + (len | 0));
        var bytes = toUnsignedBytes(s, this._charset);
        this._stream.write(bytes);
      };
      OutputStreamWriter.prototype.flush = function () { if (this._stream && this._stream.flush) this._stream.flush(); };
      OutputStreamWriter.prototype.close = function () { this.flush(); if (this._stream && this._stream.close) this._stream.close(); };

      function BufferedWriter(writer) {
        if (!(this instanceof BufferedWriter)) return new BufferedWriter(writer);
        this._writer = writer;
      }
      BufferedWriter.prototype.write = function (str, off, len) {
        if (off !== undefined && len !== undefined) this._writer.write(str, off, len);
        else this._writer.write(str);
      };
      BufferedWriter.prototype.newLine = function () { this._writer.write("\n"); };
      BufferedWriter.prototype.flush = function () { if (this._writer && this._writer.flush) this._writer.flush(); };
      BufferedWriter.prototype.close = function () { this.flush(); if (this._writer && this._writer.close) this._writer.close(); };

      Packages.java.io.ByteArrayInputStream = attachIdentity(ByteArrayInputStream, "java.io.ByteArrayInputStream");
      Packages.java.io.ByteArrayOutputStream = attachIdentity(ByteArrayOutputStream, "java.io.ByteArrayOutputStream");
      Packages.java.io.DataOutputStream = attachIdentity(DataOutputStream, "java.io.DataOutputStream");
      Packages.java.io.BufferedOutputStream = attachIdentity(BufferedOutputStream, "java.io.BufferedOutputStream");
      Packages.java.io.InputStreamReader = attachIdentity(InputStreamReader, "java.io.InputStreamReader");
      Packages.java.io.StringReader = attachIdentity(StringReader, "java.io.StringReader");
      Packages.java.io.BufferedReader = attachIdentity(BufferedReader, "java.io.BufferedReader");
      Packages.java.io.OutputStreamWriter = attachIdentity(OutputStreamWriter, "java.io.OutputStreamWriter");
      Packages.java.io.BufferedWriter = attachIdentity(BufferedWriter, "java.io.BufferedWriter");

      // ---- java.util.zip: Inflater, InflaterInputStream, Deflater, DeflaterOutputStream, GZIPInputStream, GZIPOutputStream ----
      ensurePath("java.util.zip");

      function Inflater(nowrap) {
        if (!(this instanceof Inflater)) return new Inflater(nowrap);
        this._nowrap = Boolean(nowrap);
        this._input = [];
        this._output = [];
        this._outPos = 0;
        this._finished = false;
        this._needsInput = true;
      }
      Inflater.prototype.setInput = function (buf, offset, length) {
        var u = toUnsignedBytes(buf);
        var hasSlice = (offset !== undefined && length !== undefined);
        var start = hasSlice ? (offset | 0) : 0;
        var count = hasSlice ? (length | 0) : (u.length - start);
        for (var i = 0; i < count && (start + i) < u.length; i++) {
          this._input.push(u[start + i]);
        }
        this._needsInput = false;
        var inflated = _nativeInflate(this._input, this._nowrap, false);
        if (Array.isArray(inflated)) {
          this._output = inflated;
          this._finished = true;
        }
      };
      Inflater.prototype.inflate = function (buf, offset, length) {
        if (this._outPos >= this._output.length) {
          this._needsInput = !this._finished;
          return 0;
        }
        var hasSlice = (offset !== undefined && length !== undefined);
        var off = hasSlice ? (offset | 0) : 0;
        var want = hasSlice ? (length | 0) : (buf ? buf.length : 0);
        var avail = Math.min(want, this._output.length - this._outPos);
        for (var i = 0; i < avail; i++) {
          buf[off + i] = toJavaByte(this._output[this._outPos++]);
        }
        return avail;
      };
      Inflater.prototype.finished = function () { return this._finished && this._outPos >= this._output.length; };
      Inflater.prototype.needsInput = function () { return this._needsInput || (!this._finished && this._outPos >= this._output.length); };
      Inflater.prototype.reset = function () {
        this._input = []; this._output = []; this._outPos = 0; this._finished = false; this._needsInput = true;
      };
      Inflater.prototype.end = function () {};

      function InflaterInputStream(inputStream, inflater) {
        if (!(this instanceof InflaterInputStream)) return new InflaterInputStream(inputStream, inflater);
        this._src = inputStream;
        this._nowrap = Boolean(inflater && inflater._nowrap);
        this._inner = null;
      }
      InflaterInputStream.prototype._materialize = function () {
        if (this._inner) return this._inner;
        var compressed = readAllStreamBytes(this._src);
        var inflated = _nativeInflate(compressed, this._nowrap, false);
        this._inner = new ByteArrayInputStream(Array.isArray(inflated) ? inflated : []);
        return this._inner;
      };
      InflaterInputStream.prototype._drainRemainingUnsigned = function () { return this._materialize()._drainRemainingUnsigned(); };
      InflaterInputStream.prototype.read = function (buf, off, len) {
        var inner = this._materialize();
        if (arguments.length === 0) return inner.read();
        if (off !== undefined && len !== undefined) return inner.read(buf, off, len);
        return inner.read(buf);
      };
      InflaterInputStream.prototype.readAllBytes = function () { return this._materialize().readAllBytes(); };
      InflaterInputStream.prototype.close = function () { if (this._src && this._src.close) this._src.close(); };

      function GZIPInputStream(inputStream) {
        if (!(this instanceof GZIPInputStream)) return new GZIPInputStream(inputStream);
        this._src = inputStream;
        this._inner = null;
      }
      GZIPInputStream.prototype._materialize = function () {
        if (this._inner) return this._inner;
        var compressed = readAllStreamBytes(this._src);
        var decompressed = _nativeInflate(compressed, false, true);
        this._inner = new ByteArrayInputStream(Array.isArray(decompressed) ? decompressed : []);
        return this._inner;
      };
      GZIPInputStream.prototype._drainRemainingUnsigned = function () { return this._materialize()._drainRemainingUnsigned(); };
      GZIPInputStream.prototype.read = function (buf, off, len) {
        var inner = this._materialize();
        if (arguments.length === 0) return inner.read();
        if (off !== undefined && len !== undefined) return inner.read(buf, off, len);
        return inner.read(buf);
      };
      GZIPInputStream.prototype.readAllBytes = function () { return this._materialize().readAllBytes(); };
      GZIPInputStream.prototype.close = function () { if (this._src && this._src.close) this._src.close(); };

      function GZIPOutputStream(outputStream) {
        if (!(this instanceof GZIPOutputStream)) return new GZIPOutputStream(outputStream);
        this._out = outputStream;
        this._buf = [];
        this._finished = false;
      }
      GZIPOutputStream.prototype.write = function (a, off, len) {
        if (typeof a === "number") { this._buf.push(a & 255); return; }
        var u = toUnsignedBytes(a);
        var hasSlice = (off !== undefined && len !== undefined);
        var start = hasSlice ? (off | 0) : 0;
        var count = hasSlice ? (len | 0) : (u.length - start);
        for (var i = 0; i < count && (start + i) < u.length; i++) this._buf.push(u[start + i]);
      };
      GZIPOutputStream.prototype.finish = function () {
        if (this._finished) return;
        this._finished = true;
        var compressed = _nativeGzip(this._buf, "");
        if (this._out && typeof this._out.write === "function") {
          this._out.write(compressed);
        }
      };
      GZIPOutputStream.prototype.flush = function () { if (this._out && this._out.flush) this._out.flush(); };
      GZIPOutputStream.prototype.close = function () {
        this.finish();
        if (this._out && this._out.close) this._out.close();
      };

      function Deflater(level, nowrap) {
        if (!(this instanceof Deflater)) return new Deflater(level, nowrap);
        this._nowrap = Boolean(arguments.length >= 2 ? nowrap : false);
        this._input = [];
        this._output = [];
        this._outPos = 0;
        this._finished = false;
      }
      Deflater.prototype.setInput = function (buf, off, len) {
        var u = toUnsignedBytes(buf);
        var hasSlice = (off !== undefined && len !== undefined);
        var start = hasSlice ? (off | 0) : 0;
        var count = hasSlice ? (len | 0) : (u.length - start);
        for (var i = 0; i < count && (start + i) < u.length; i++) this._input.push(u[start + i]);
      };
      Deflater.prototype.finish = function () {
        this._output = _nativeDeflate(this._input, this._nowrap);
        this._finished = true;
      };
      Deflater.prototype.deflate = function (buf, off, len) {
        if (!this._finished) this.finish();
        if (this._outPos >= this._output.length) return 0;
        var hasSlice = (off !== undefined && len !== undefined);
        var start = hasSlice ? (off | 0) : 0;
        var want = hasSlice ? (len | 0) : (buf ? buf.length : 0);
        var avail = Math.min(want, this._output.length - this._outPos);
        for (var i = 0; i < avail; i++) buf[start + i] = toJavaByte(this._output[this._outPos++]);
        return avail;
      };
      Deflater.prototype.finished = function () { return this._finished && this._outPos >= this._output.length; };
      Deflater.prototype.end = function () {};

      function DeflaterOutputStream(outputStream, deflater) {
        if (!(this instanceof DeflaterOutputStream)) return new DeflaterOutputStream(outputStream, deflater);
        this._out = outputStream;
        this._nowrap = Boolean(deflater && deflater._nowrap);
        this._buf = [];
        this._finished = false;
      }
      DeflaterOutputStream.prototype.write = function (a, off, len) {
        if (typeof a === "number") { this._buf.push(a & 255); return; }
        var u = toUnsignedBytes(a);
        var hasSlice = (off !== undefined && len !== undefined);
        var start = hasSlice ? (off | 0) : 0;
        var count = hasSlice ? (len | 0) : (u.length - start);
        for (var i = 0; i < count && (start + i) < u.length; i++) this._buf.push(u[start + i]);
      };
      DeflaterOutputStream.prototype.finish = function () {
        if (this._finished) return;
        this._finished = true;
        var compressed = _nativeDeflate(this._buf, this._nowrap);
        if (this._out && typeof this._out.write === "function") this._out.write(compressed);
      };
      DeflaterOutputStream.prototype.flush = function () { if (this._out && this._out.flush) this._out.flush(); };
      DeflaterOutputStream.prototype.close = function () {
        this.finish();
        if (this._out && this._out.close) this._out.close();
      };

      Packages.java.util.zip.Inflater = attachIdentity(Inflater, "java.util.zip.Inflater");
      Packages.java.util.zip.InflaterInputStream = attachIdentity(InflaterInputStream, "java.util.zip.InflaterInputStream");
      Packages.java.util.zip.GZIPInputStream = attachIdentity(GZIPInputStream, "java.util.zip.GZIPInputStream");
      Packages.java.util.zip.GZIPOutputStream = attachIdentity(GZIPOutputStream, "java.util.zip.GZIPOutputStream");
      Packages.java.util.zip.Deflater = attachIdentity(Deflater, "java.util.zip.Deflater");
      Packages.java.util.zip.DeflaterOutputStream = attachIdentity(DeflaterOutputStream, "java.util.zip.DeflaterOutputStream");

      // ---- java.net.HttpURLConnection & javax.net.ssl.HttpsURLConnection ----
      ensurePath("java.net");
      ensurePath("javax.net.ssl");

      function HttpURLConnectionImpl(urlString) {
        this._url = String(urlString || "");
        this._method = "GET";
        this._headers = {};
        this._doOutput = false;
        this._doInput = true;
        this._outStream = null;
        this._executed = false;
        this._response = null;
        this._connectTimeout = 0;
        this._readTimeout = 0;
        this._followRedirects = true;
      }
      var HUC = HttpURLConnectionImpl.prototype;
      HUC.setRequestMethod = function (m) { this._method = String(m || "GET").toUpperCase(); };
      HUC.getRequestMethod = function () { return this._method; };
      HUC.setRequestProperty = function (k, v) { if (k != null) this._headers[String(k)] = String(v === undefined || v === null ? "" : v); };
      HUC.addRequestProperty = function (k, v) {
        if (k == null) return;
        var key = String(k);
        var val = String(v === undefined || v === null ? "" : v);
        this._headers[key] = this._headers[key] ? (this._headers[key] + ", " + val) : val;
      };
      HUC.setDoOutput = function (flag) { this._doOutput = Boolean(flag); };
      HUC.setDoInput = function (flag) { this._doInput = Boolean(flag); };
      function connectionTimeout(ms) {
        var value = Number(ms);
        if (!Number.isInteger(value) || value < 0 || value > 2147483647) {
          throw new Error("java.lang.IllegalArgumentException: invalid timeout");
        }
        return value;
      }
      HUC.setConnectTimeout = function (ms) { this._connectTimeout = connectionTimeout(ms); };
      HUC.setReadTimeout = function (ms) { this._readTimeout = connectionTimeout(ms); };
      HUC.getConnectTimeout = function () { return this._connectTimeout; };
      HUC.getReadTimeout = function () { return this._readTimeout; };
      HUC.setInstanceFollowRedirects = function (flag) { this._followRedirects = Boolean(flag); };
      HUC.getInstanceFollowRedirects = function () { return this._followRedirects; };
      HUC.setUseCaches = function () {};
      HUC.getOutputStream = function () {
        if (this._method === "GET") this._method = "POST";
        this._doOutput = true;
        if (!this._outStream) this._outStream = new ByteArrayOutputStream();
        return this._outStream;
      };
      HUC._executeIfNeeded = function () {
        if (this._executed) return this._response;
        var targetURL = (typeof __absoluteLegadoURL === "function")
          ? (__absoluteLegadoURL(this._url) || this._url)
          : this._url;
        var bodyPayload = this._outStream ? this._outStream.toByteArray() : null;
        var raw = _nativeJavaHTTPExecute(targetURL, this._method, bodyPayload, this._headers, {
          followRedirects: this._followRedirects, connectTimeout: this._connectTimeout, readTimeout: this._readTimeout
        });
        if (!raw || raw.error) throw new Error("java.io.IOException: " + (raw && raw.error || "HTTP request failed"));
        // URLSession transparently decodes gzip/deflate/br bodies; strip stale
        // Content-Encoding so scripts do not try to gunzip already-plain bytes.
        var cleanHeaders = {};
        var rawHeaders = (raw && raw.headers && typeof raw.headers === "object") ? raw.headers : {};
        for (var k in rawHeaders) {
          if (!Object.prototype.hasOwnProperty.call(rawHeaders, k)) continue;
          if (k.toLowerCase() === "content-encoding") continue;
          cleanHeaders[k] = String(rawHeaders[k]);
        }
        this._response = {
          statusCode: Number(raw && raw.statusCode ? raw.statusCode : 0),
          headers: cleanHeaders,
          rawBodyBase64: String(raw.rawBodyBase64 || ""),
          rawBodyLength: Number(raw.rawBodyLength || 0),
          url: String(raw && raw.url ? raw.url : targetURL)
        };
        this._executed = true;
        return this._response;
      };
      HUC.connect = function () { this._executeIfNeeded(); };
      HUC.getResponseCode = function () { return this._executeIfNeeded().statusCode; };
      HUC.getResponseMessage = function () {
        var code = this.getResponseCode();
        return code >= 200 && code < 300 ? "OK" : ("HTTP " + code);
      };
      HUC.getHeaderField = function (name) {
        var headers = this._executeIfNeeded().headers;
        if (typeof name === "number") {
          var keys = Object.keys(headers);
          return keys[name] !== undefined ? headers[keys[name]] : null;
        }
        var needle = String(name || "").toLowerCase();
        for (var k in headers) {
          if (Object.prototype.hasOwnProperty.call(headers, k) && k.toLowerCase() === needle) {
            return headers[k];
          }
        }
        return null;
      };
      HUC.getHeaderFields = function () {
        var headers = this._executeIfNeeded().headers;
        var map = typeof Packages.java.util.HashMap === "function" ? new Packages.java.util.HashMap() : {};
        for (var k in headers) {
          if (!Object.prototype.hasOwnProperty.call(headers, k)) continue;
          var arr = [headers[k]];
          if (typeof map.put === "function") map.put(k, arr); else map[k] = arr;
        }
        return map;
      };
      HUC.getContentEncoding = function () { return this.getHeaderField("Content-Encoding"); };
      HUC.getContentType = function () { return this.getHeaderField("Content-Type"); };
      HUC.getContentLength = function () { return this._executeIfNeeded().rawBodyLength; };
      HUC.getInputStream = function () {
        var res = this._executeIfNeeded();
        if (res.statusCode >= 400) throw new Error("java.io.IOException: HTTP " + res.statusCode);
        return new ByteArrayInputStream(_nativeBase64DecodeToByteArray(res.rawBodyBase64, 0));
      };
      HUC.getErrorStream = function () {
        var res = this._executeIfNeeded();
        return res.statusCode >= 400 && res.rawBodyLength > 0
          ? new ByteArrayInputStream(_nativeBase64DecodeToByteArray(res.rawBodyBase64, 0)) : null;
      };
      HUC.disconnect = function () {};

      Packages.java.net.HttpURLConnection = attachIdentity(HttpURLConnectionImpl, "java.net.HttpURLConnection");
      Packages.javax.net.ssl.HttpsURLConnection = attachIdentity(HttpURLConnectionImpl, "javax.net.ssl.HttpsURLConnection");

      // Install or enhance java.net.URL so `new URL(spec).openConnection()` always works.
      var OrigJavaURL = typeof Packages.java.net.URL === "function" ? Packages.java.net.URL : null;
      Packages.java.net.URL = attachIdentity(function (a, b) {
        var resolved = "";
        if (arguments.length >= 2 && a !== null && a !== undefined) {
          var baseStr = typeof a === "object" && typeof a.toString === "function" ? a.toString() : String(a);
          var relStr = String(b === undefined || b === null ? "" : b);
          if (/^https?:\/\//i.test(relStr)) {
            resolved = relStr;
          } else if (typeof __absoluteLegadoURL === "function") {
            resolved = __absoluteLegadoURL(relStr, baseStr) || (baseStr + relStr);
          } else {
            resolved = baseStr + relStr;
          }
        } else {
          resolved = String(a === undefined || a === null ? "" : a);
        }
        if (OrigJavaURL) {
          var wrapped = arguments.length >= 2 ? new OrigJavaURL(a, b) : new OrigJavaURL(a);
          if (wrapped && typeof wrapped === "object" && typeof wrapped.openConnection !== "function") {
            wrapped.openConnection = function () {
              return new HttpURLConnectionImpl(typeof wrapped.toString === "function" ? wrapped.toString() : resolved);
            };
          }
          return wrapped;
        }
        var parsed = parseHttpUrlParts(resolved) || { scheme: "https", host: "", port: -1, segments: [], queryPairs: [], fragment: null };
        var pathPart = "/" + parsed.segments.join("/");
        var qIdx = resolved.indexOf("?");
        var hIdx = resolved.indexOf("#");
        var queryPart = qIdx >= 0 ? resolved.slice(qIdx + 1, hIdx >= 0 ? hIdx : resolved.length) : null;
        return {
          getProtocol: function () { return parsed.scheme; },
          getHost: function () { return parsed.host; },
          getPort: function () { return parsed.port; },
          getPath: function () { return pathPart; },
          getQuery: function () { return queryPart; },
          getFile: function () { return queryPart ? (pathPart + "?" + queryPart) : pathPart; },
          getRef: function () { return parsed.fragment; },
          toExternalForm: function () { return resolved; },
          toString: function () { return resolved; },
          valueOf: function () { return resolved; },
          openConnection: function () { return new HttpURLConnectionImpl(resolved); }
        };
      }, "java.net.URL");

      // ---- okhttp3.Headers & okhttp3.HttpUrl ----
      ensurePath("okhttp3");

      function makeHeadersObject(entries) {
        var pairs = Array.isArray(entries) ? entries.slice() : [];
        return {
          __okhttpHeaders: true,
          _pairs: pairs,
          get: function (name) {
            var lower = String(name || "").toLowerCase();
            for (var i = pairs.length - 1; i >= 0; i--) {
              if (pairs[i][0].toLowerCase() === lower) return pairs[i][1];
            }
            return null;
          },
          values: function (name) {
            var lower = String(name || "").toLowerCase();
            var out = [];
            for (var i = 0; i < pairs.length; i++) {
              if (pairs[i][0].toLowerCase() === lower) out.push(pairs[i][1]);
            }
            return out;
          },
          names: function () {
            var seen = {};
            var out = [];
            for (var i = 0; i < pairs.length; i++) {
              var k = pairs[i][0];
              if (!seen[k]) { seen[k] = true; out.push(k); }
            }
            return out;
          },
          size: function () { return pairs.length; },
          name: function (i) { return pairs[i] ? pairs[i][0] : null; },
          value: function (i) { return pairs[i] ? pairs[i][1] : null; },
          toMap: function () {
            var obj = {};
            for (var i = 0; i < pairs.length; i++) obj[pairs[i][0]] = pairs[i][1];
            return obj;
          },
          toMultimap: function () {
            var obj = {};
            for (var i = 0; i < pairs.length; i++) {
              var k = pairs[i][0];
              if (!obj[k]) obj[k] = [];
              obj[k].push(pairs[i][1]);
            }
            return obj;
          }
        };
      }

      var OkHttpHeaders = {
        of: function () {
          var pairs = [];
          if (arguments.length === 1 && arguments[0] && typeof arguments[0] === "object") {
            var src = arguments[0];
            for (var k in src) {
              if (Object.prototype.hasOwnProperty.call(src, k)) pairs.push([String(k), String(src[k])]);
            }
          } else {
            for (var i = 0; i + 1 < arguments.length; i += 2) {
              pairs.push([String(arguments[i]), String(arguments[i + 1])]);
            }
          }
          return makeHeadersObject(pairs);
        },
        Builder: function () {
          var pairs = [];
          var b = {
            add: function (k, v) {
              if (arguments.length === 1 && typeof k === "string") {
                var idx = k.indexOf(":");
                if (idx > 0) pairs.push([k.slice(0, idx).trim(), k.slice(idx + 1).trim()]);
              } else {
                pairs.push([String(k), String(v === undefined || v === null ? "" : v)]);
              }
              return b;
            },
            set: function (k, v) {
              var lower = String(k).toLowerCase();
              pairs = pairs.filter(function (p) { return p[0].toLowerCase() !== lower; });
              pairs.push([String(k), String(v === undefined || v === null ? "" : v)]);
              return b;
            },
            removeAll: function (k) {
              var lower = String(k).toLowerCase();
              pairs = pairs.filter(function (p) { return p[0].toLowerCase() !== lower; });
              return b;
            },
            build: function () { return makeHeadersObject(pairs); }
          };
          return b;
        }
      };
      Packages.okhttp3.Headers = attachIdentity(OkHttpHeaders, "okhttp3.Headers");

      function parseHttpUrlParts(raw) {
        var str = String(raw || "").trim();
        var m = str.match(/^(https?):\/\/([^\/?#]+)(\/[^?#]*)?(\?[^#]*)?(#.*)?$/i);
        if (!m) return null;
        var scheme = m[1].toLowerCase();
        var authority = m[2];
        var host = authority;
        var port = scheme === "https" ? 443 : 80;
        var colon = authority.lastIndexOf(":");
        if (colon > 0 && authority.indexOf("]") < colon) {
          host = authority.slice(0, colon);
          var parsedPort = parseInt(authority.slice(colon + 1), 10);
          if (!isNaN(parsedPort)) port = parsedPort;
        }
        var pathStr = m[3] || "/";
        var segments = pathStr.replace(/^\/+/, "").split("/").filter(function (s) { return s.length > 0; });
        var queryStr = m[4] ? m[4].slice(1) : "";
        var queryPairs = [];
        if (queryStr) {
          var parts = queryStr.split("&");
          for (var i = 0; i < parts.length; i++) {
            if (!parts[i]) continue;
            var eq = parts[i].indexOf("=");
            if (eq >= 0) {
              queryPairs.push([
                _nativeURLDecode(parts[i].slice(0, eq), "UTF-8"),
                _nativeURLDecode(parts[i].slice(eq + 1), "UTF-8")
              ]);
            } else {
              queryPairs.push([_nativeURLDecode(parts[i], "UTF-8"), null]);
            }
          }
        }
        var fragment = m[5] ? m[5].slice(1) : null;
        return { scheme: scheme, host: host, port: port, segments: segments, queryPairs: queryPairs, fragment: fragment };
      }

      function buildHttpUrlObject(parts) {
        var state = {
          scheme: parts.scheme || "https",
          host: parts.host || "",
          port: parts.port || (parts.scheme === "http" ? 80 : 443),
          segments: (parts.segments || []).slice(),
          queryPairs: (parts.queryPairs || []).map(function (p) { return [p[0], p[1]]; }),
          fragment: parts.fragment || null
        };
        function formatURL() {
          var defaultPort = state.scheme === "https" ? 443 : 80;
          var authority = state.port !== defaultPort ? (state.host + ":" + state.port) : state.host;
          var path = "/" + state.segments.join("/");
          var query = "";
          if (state.queryPairs.length > 0) {
            query = "?" + state.queryPairs.map(function (p) {
              var ek = encodeURIComponent(p[0]);
              return p[1] === null ? ek : (ek + "=" + encodeURIComponent(p[1]));
            }).join("&");
          }
          var frag = state.fragment !== null ? ("#" + state.fragment) : "";
          return state.scheme + "://" + authority + path + query + frag;
        }
        function makeBuilder() {
          var draft = {
            scheme: state.scheme,
            host: state.host,
            port: state.port,
            segments: state.segments.slice(),
            queryPairs: state.queryPairs.map(function (p) { return [p[0], p[1]]; }),
            fragment: state.fragment
          };
          var b = {
            scheme: function (s) { draft.scheme = String(s || "https").toLowerCase(); return b; },
            host: function (h) { draft.host = String(h || ""); return b; },
            port: function (p) { draft.port = Number(p) | 0; return b; },
            addPathSegment: function (seg) { draft.segments.push(encodeURIComponent(String(seg || ""))); return b; },
            addEncodedPathSegment: function (seg) { draft.segments.push(String(seg || "")); return b; },
            addQueryParameter: function (k, v) { draft.queryPairs.push([String(k), v === null || v === undefined ? null : String(v)]); return b; },
            setQueryParameter: function (k, v) {
              var key = String(k);
              draft.queryPairs = draft.queryPairs.filter(function (p) { return p[0] !== key; });
              draft.queryPairs.push([key, v === null || v === undefined ? null : String(v)]);
              return b;
            },
            removeAllQueryParameters: function (k) {
              var key = String(k);
              draft.queryPairs = draft.queryPairs.filter(function (p) { return p[0] !== key; });
              return b;
            },
            fragment: function (f) { draft.fragment = f === null || f === undefined ? null : String(f); return b; },
            build: function () { return buildHttpUrlObject(draft); }
          };
          return b;
        }
        var urlText = formatURL();
        return {
          __okhttpHttpUrl: true,
          scheme: function () { return state.scheme; },
          host: function () { return state.host; },
          port: function () { return state.port; },
          encodedPath: function () { return "/" + state.segments.join("/"); },
          pathSegments: function () { return state.segments.slice(); },
          queryParameter: function (name) {
            for (var i = 0; i < state.queryPairs.length; i++) {
              if (state.queryPairs[i][0] === String(name)) return state.queryPairs[i][1];
            }
            return null;
          },
          queryParameterNames: function () {
            var seen = {}, out = [];
            for (var i = 0; i < state.queryPairs.length; i++) {
              var k = state.queryPairs[i][0];
              if (!seen[k]) { seen[k] = true; out.push(k); }
            }
            return out;
          },
          newBuilder: function () { return makeBuilder(); },
          toString: function () { return urlText; },
          valueOf: function () { return urlText; }
        };
      }

      var OkHttpUrl = {
        parse: function (raw) {
          var parts = parseHttpUrlParts(raw);
          return parts ? buildHttpUrlObject(parts) : null;
        },
        get: function (raw) {
          var parsed = OkHttpUrl.parse(raw);
          if (!parsed) throw new Error("java.lang.IllegalArgumentException: Invalid URL: " + raw);
          return parsed;
        },
        Builder: function () {
          return buildHttpUrlObject({ scheme: "https", host: "", port: 443, segments: [], queryPairs: [], fragment: null }).newBuilder();
        }
      };
      Packages.okhttp3.HttpUrl = attachIdentity(OkHttpUrl, "okhttp3.HttpUrl");

      // ---- android.webkit.CookieManager ----
      ensurePath("android.webkit");
      var cookieManagerSingleton = {
        getCookie: function (url) {
          if (typeof cookie !== "undefined" && cookie && typeof cookie.getCookie === "function") {
            return cookie.getCookie(String(url || "")) || "";
          }
          return "";
        },
        setCookie: function (url, value) {
          if (typeof cookie !== "undefined" && cookie && typeof cookie.setCookie === "function") {
            cookie.setCookie(String(url || ""), String(value || ""));
          }
        },
        removeAllCookies: function () {
          if (typeof cookie !== "undefined" && cookie && typeof cookie.removeCookie === "function") {
            cookie.removeCookie("");
          }
        },
        flush: function () {}
      };
      Packages.android.webkit.CookieManager = attachIdentity({
        getInstance: function () { return cookieManagerSingleton; }
      }, "android.webkit.CookieManager");
    })(typeof globalThis !== "undefined" ? globalThis : this);
    """#
}
