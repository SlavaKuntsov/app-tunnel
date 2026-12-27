const test = require("node:test");
const assert = require("node:assert/strict");

function event() {
  let callback;
  return {addListener(fn) { callback = fn; }, send(...args) { callback(...args); }};
}

const original = {levelOfControl: "controllable_by_this_extension", value: {mode: "system"}};
let current = original;
const replies = [];
const port = {
  onMessage: event(), onDisconnect: event(),
  postMessage({status}) { replies.push(status); }
};
global.chrome = {
  storage: {onChanged: event(), local: {get: async () => ({})}},
  proxy: {settings: {
    async get() { return current; },
    async clear() { current = original; },
    async set({value}) { current = {levelOfControl: "controlled_by_this_extension", value}; }
  }},
  runtime: {onMessage: event(), connectNative: () => port, onStartup: event(), onInstalled: event()},
  alarms: {create() {}, onAlarm: event()},
  action: {onClicked: event(), async setBadgeText() {}}
};
global.importScripts = () => {};
global.routingScript = require("../ChromeExtension/rules.js").routingScript;
require("../ChromeExtension/worker.js");
const flush = () => new Promise(resolve => setImmediate(resolve));

test("Switch VPN, direct and reset in order", async () => {
  for (const [mode, number] of [["vpn", 19851], ["direct", 19852]]) {
    port.onMessage.send({mode});
    await flush();
    assert.equal(replies.pop(), mode);
    assert.deepEqual(current.value.rules.singleProxy, {scheme:"socks5", host:"127.0.0.1", port:number});
  }
  port.onMessage.send({mode:"system"});
  await flush();
  assert.equal(replies.pop(), "system");
  assert.equal(current, original);
});

test("Do not override policy or unknown commands", async () => {
  current = {levelOfControl:"not_controllable"};
  port.onMessage.send({mode:"direct"});
  port.onMessage.send({mode:"arbitrary"});
  await flush();
  assert.deepEqual(replies.splice(0), ["blocked", "error"]);
  assert.equal(current.levelOfControl, "not_controllable");
  current = original;
});

test("Apply old lists and update VPN immediately when sites are disabled", async () => {
  const rules = {kind:"only", sites:["example.org", "example.net"]};
  chrome.storage.local.get = async () => rules;
  port.onMessage.send({mode:"vpn", direct:"yes"});
  await flush();
  assert.match(current.value.pacScript.data, /example.org/);
  rules.disabledSites = ["example.org"];
  chrome.storage.onChanged.send({disabledSites:{}}, "local");
  await flush();
  assert.doesNotMatch(current.value.pacScript.data, /example.org/);
  assert.match(current.value.pacScript.data, /example.net/);
  rules.disabledSites = rules.sites;
  chrome.storage.onChanged.send({disabledSites:{}}, "local");
  await flush();
  assert.match(current.value.pacScript.data, /var sites = \[\]/);
  chrome.storage.local.get = async () => ({});
  replies.length = 0;
});

test("Restore on native disconnect during queued changes", async () => {
  port.onMessage.send({mode:"vpn"});
  port.onMessage.send({mode:"direct"});
  port.onDisconnect.send();
  await flush();
  assert.equal(current, original);
});

const {domains, routingScript} = require("../ChromeExtension/rules.js");
test("Normalize domains and reject unsafe hostnames", () => {
  assert.deepEqual(domains("https://Example.org/path\nexample.org"), ["example.org"]);
  assert.throws(() => domains("*.org"));
  assert.throws(() => domains("bad;domain.org"));
});
test("Rules invert the proxy selection", () => {
  assert.match(routingScript("only", ["example.org"]), /return "SOCKS5 127.0.0.1:19851";[^]*return "SOCKS5 127.0.0.1:19853"/);
  assert.match(routingScript("except", ["example.org"]), /return "SOCKS5 127.0.0.1:19853";[^]*return "SOCKS5 127.0.0.1:19851"/);
});
