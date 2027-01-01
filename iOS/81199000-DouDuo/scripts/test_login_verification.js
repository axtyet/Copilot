const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const source = fs.readFileSync(path.join(__dirname, '../DouDuo/DYAppLogin.swift'), 'utf8');
const base = source.match(/private static let base = #"""([\s\S]*?)"""#/)[1];
const poll = source.match(/web\.callAsyncJavaScript\(Self\.base \+ #"""([\s\S]*?)"""#/)[1];

function snapshot(texts, frameCount = 0) {
    const node = (innerText, width, height) => ({
        innerText, childElementCount: 0, getBoundingClientRect: () => ({ width, height }),
    });
    const labels = texts.map(text => node(text, 100, 20));
    const frames = Array.from({ length: frameCount }, () => node('', 300, 200));
    const document = {
        querySelectorAll: selector => ({ '*': labels, img: [], iframe: frames, 'img,canvas,iframe': [] })[selector],
    };
    class HTMLInputElement { set value(_) {} }
    return JSON.parse(vm.runInNewContext(`(() => { ${base}\n${poll}\n })()`, {
        document, HTMLInputElement, location: { pathname: '/login_page' }, window: {},
    }));
}

const normal = ['扫码登录', '如何扫码', '「抖音APP」', '扫一扫', '验证码登录', '密码登录'];
assert.equal(snapshot(normal).verify, false, '普通扫码和验证码页保留原生表单');
assert.equal(snapshot([...normal, '二维码失效', '点击刷新']).verify, false, '普通二维码过期不等于身份验证');
assert.equal(snapshot([...normal, '使用原设备扫码', '「抖音 APP」']).verify, true, '原设备扫码必须露出官方验证页');
assert.equal(snapshot([...normal, '选择其他验证方式']).verify, true, '二次验证的备选入口必须可见');
assert.equal(snapshot([...normal, '身份验证', '手机刷脸验证', '扫码验证']).verify, true, '二次验证不可降级为普通扫码');
assert.equal(snapshot([...normal, '拖动滑块']).verify, true, '验证码页面仍露出');
assert.equal(snapshot(normal, 1).verify, true, 'iframe 验证仍露出');
for (const prompt of ['请使用抖音APP扫一扫', '抖音App扫码']) {
    const result = snapshot([...normal, prompt]);
    assert.equal(result.verify, false, '通用扫码提示不能单独打开验证页');
    assert.equal(result.scanPrompt, true, '短信提交后仍能识别通用扫码提示');
}
assert.equal(snapshot(normal).scanPrompt, false, '普通扫码标签不算验证提示');
assert.match(source, /Button\("回到登录"\) \{ page\.returnToLogin\(\)/, '返回按钮须复位官方页面，避免验证持续重开');
assert.match(source, /func login\(phone: String, code: String, area: String = "86"\) \{(?:(?!busy = true)[\s\S])*?guard ready else \{[^}]*\{[^}]*\}[^}]*return[^}]*\}[\s\S]*?busy = true/, '登录页重载时不能锁定表单');
// 区号：把填手机号那段脚本放进假页面里真跑一遍
const fill = source.match(/func js\(fillPhone phone: String, area: String\) -> String \{\s*base \+ """([\s\S]*?)"""/)[1];
async function fillPhone(area, phone, hasAreaInput = true) {
    class HTMLInputElement {
        constructor(v, placeholder = '') { this._v = v; this.placeholder = placeholder; }
        get value() { return this._v; } set value(v) { this._v = v; }
        focus() {} dispatchEvent() {}
    }
    const areaInput = new HTMLInputElement('+86'), phoneInput = new HTMLInputElement('', '请输入手机号');
    const document = {
        querySelector: q => (q.includes('web-login-area-code-input') && hasAreaInput ? areaInput : null),
        querySelectorAll: q => (q === 'input' ? [areaInput, phoneInput] : []),
    };
    const js = fill.replaceAll('\\(area)', area).replaceAll('\\(phone)', phone).replaceAll('\\\\', '\\');
    const result = await vm.runInNewContext(`(async () => { ${base}\n${js}\nreturn 'filled'; })()`, {
        document, HTMLInputElement, Event: class {}, setTimeout: fn => fn(),
    });
    return { result, area: areaInput.value, phone: phoneInput.value };
}
(async () => {
    assert.deepEqual(await fillPhone('86', '13800138000'), { result: 'filled', area: '+86', phone: '13800138000' }, '大陆号照旧');
    assert.deepEqual(await fillPhone('81', '9012345678'), { result: 'filled', area: '+81', phone: '9012345678' }, '境外号要先换区号');
    assert.deepEqual(await fillPhone('81', '9012345678', false), { result: 'no-area-input', area: '+86', phone: '' }, '没有区号框时不拿 +86 去发');
    assert.equal((await fillPhone('86', '13800138000', false)).result, 'filled', '没有区号框时大陆号仍能登录');
    console.log('Login verification: all cases passed');
})().catch(e => { console.error(e); process.exit(1); });
