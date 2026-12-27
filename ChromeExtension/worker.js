importScripts("rules.js");
let requested = "system";
let available = false;
let status = "system";
const settings = chrome.proxy.settings;
const ports = {vpn: 19851, direct: 19852};
let channel;
let queue = Promise.resolve();

async function apply(mode) {
  const current = await settings.get({incognito: false});
  const owned = current.levelOfControl === "controlled_by_this_extension";
  if (mode === "system") {
    await settings.clear({scope: "regular"});
    return "system";
  }
  if (!Object.hasOwn(ports, mode)) throw Error("Unknown mode");
  if (!owned && current.levelOfControl !== "controllable_by_this_extension") return "blocked";
  const {kind = "all", sites = [], disabledSites = []} = await chrome.storage.local.get(["kind", "sites", "disabledSites"]);
  if (mode === "vpn" && kind !== "all") {
    if (!available) {
      await settings.clear({scope: "regular"});
      return "error";
    }
    const value = {mode: "pac_script", pacScript: {mandatory: true, data: routingScript(kind, sites.filter(site => !disabledSites.includes(site)))}};
    await settings.set({value, scope: "regular"});
    const result = await settings.get({incognito: false});
    return result.levelOfControl === "controlled_by_this_extension" && result.value.mode === "pac_script" ? mode : "blocked";
  }
  const singleProxy = {scheme: "socks5", host: "127.0.0.1", port: ports[mode]};
  await settings.set({value: {mode: "fixed_servers", rules: {singleProxy}}, scope: "regular"});
  const result = await settings.get({incognito: false});
  const actual = result.value.rules?.singleProxy;
  return result.levelOfControl === "controlled_by_this_extension" &&
    actual?.host === singleProxy.host && actual.port === singleProxy.port &&
    actual.scheme === singleProxy.scheme ? mode : "blocked";
}

function sync(mode, port) {
  queue = queue.then(async () => {

    try { status = await apply(mode); } catch { status = "error"; }
    await chrome.action.setBadgeText({text: {vpn:"VPN", direct:"OFF", system:""}[status] ?? "!"});
    if (channel && channel === port) port.postMessage({status});
  }).catch(() => { status = "error"; });
  return queue;
}

function connect() {
  if (channel) return;
  const port = chrome.runtime.connectNative("local.apptunnel.chrome");
  channel = port;
  port.onMessage.addListener(({mode, direct}) => {
    requested = mode;
    available = direct === "yes";
    sync(mode, port);
  });
  port.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    channel = undefined;
    requested = "system";
    sync("system");
  });
}
chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
chrome.alarms.onAlarm.addListener(connect);
chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.url !== chrome.runtime.getURL("popup.html")) return;
  if (message === "state") respond(channel ? status : "offline");
});
chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && requested === "vpn" &&
      ["kind", "sites", "disabledSites"].some(key => key in changes)) {
    sync(requested, channel);
  }
});
chrome.alarms.create("reconnect", {periodInMinutes: 0.5});
connect();
