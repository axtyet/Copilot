export const HOST = 'dev.linker.launcher';
export const TRACE_URL = 'https://www.cloudflare.com/cdn-cgi/trace';
export const DEFAULT_POLICY = {samples: 3, timeout: 6, maxMs: 2500, maxJitter: 1000};

export function siteUrl(value) {
  let url;
  try { url = new URL(value); } catch { throw new Error('请输入完整网址，例如 https://chatgpt.com'); }
  if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || value.length > 2048) {
    throw new Error('只支持不含账号密码的 HTTP / HTTPS 网址');
  }
  return url.href;
}

export function makeSite(input, id = crypto.randomUUID()) {
  const url = siteUrl(String(input.url || '').trim());
  const healthUrl = siteUrl(String(input.healthUrl || url).trim());
  if (new URL(url).origin !== new URL(healthUrl).origin) throw new Error('检查地址必须与启动网站同源');
  const name = String(input.name || '').trim();
  const country = String(input.country || '').trim().toUpperCase();
  if (!name || name.length > 60) throw new Error('网站名称请填写 1–60 个字符');
  if (country && !/^[A-Z]{2}$/.test(country)) throw new Error('国家代码请填写两位英文，例如 US / TW / JP');
  return {id, name, url, healthUrl, node: String(input.node || ''), country};
}

export function parseTrace(text) {
  const fields = Object.fromEntries(text.split('\n').filter(l => l.includes('=')).map(l => [l.slice(0, l.indexOf('=')), l.slice(l.indexOf('=') + 1)]));
  if (!fields.ip || !/^[0-9a-fA-F:.]+$/.test(fields.ip) || !/^[A-Z]{2}$/.test(fields.loc || '')) throw new Error('浏览器没有返回有效的出口信息');
  return {ip: fields.ip, country: fields.loc};
}

export function assertBinding(config, site) {
  if (!config.enabled || !config.proxy || !config.node) throw new Error('请先为当前 Profile 启用一条线路');
  if (!site.node) throw new Error('请先给这个网站绑定线路');
  if (site.node !== config.node) throw new Error('当前 Profile 线路与网站绑定线路不同，已拦截；请切换线路或修改网站绑定');
}

export function assertProxy(setting, proxy) {
  const server = setting.value?.rules?.singleProxy;
  if (setting.levelOfControl !== 'controlled_by_this_extension' || setting.value?.mode !== 'fixed_servers' ||
      server?.scheme !== 'http' || server.host !== proxy.host || server.port !== proxy.port ||
      JSON.stringify(setting.value.rules.bypassList || []) !== JSON.stringify(['<-loopback>'])) {
    throw new Error('浏览器代理未按当前 Profile 生效，可能被其他扩展或策略覆盖，已拦截启动');
  }
}

export function assertExit(expected, observed, country) {
  if (expected.ip !== observed.ip || expected.country !== observed.country) throw new Error('浏览器出口与线路检查出口不同，已拦截；轮换 IP 的线路也可能触发此保护');
  if (country && observed.country !== country) throw new Error(`出口国家不符合要求：当前 ${observed.country}，要求 ${country}`);
}

export function assertFresh(result, now = Date.now()) {
  if (!Number.isFinite(result.checkedAt) || now - result.checkedAt > 10000 || result.checkedAt > now + 1000) throw new Error('检查结果已过期，请重新检查');
}

export function assertGuardSample(sample, lastMs, policy) {
  if (!sample?.ok || !Number.isFinite(sample.ms)) throw new Error('网站连续守护检查连接失败');
  if (sample.ms > policy.maxMs) throw new Error(`网站连接过慢（${sample.ms} ms）`);
  if (Number.isFinite(lastMs) && Math.abs(sample.ms - lastMs) > policy.maxJitter) throw new Error(`网站连接波动过大（${Math.abs(sample.ms-lastMs)} ms）`);
}
