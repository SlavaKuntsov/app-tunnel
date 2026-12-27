function domains(input) {
  const values = input.trim().split(/[\s,]+/).filter(Boolean);
  if (values.length > 200) throw Error("Допустимо до 200 сайтов.");
  return [...new Set(values.map(value => {
    let host;
    try {
      const url = new URL(value.includes("://") ? value : "https://" + value);
      if (!["http:", "https:"].includes(url.protocol) || url.username || url.password) throw Error();
      host = url.hostname.replace(/\.$/, "");
    } catch { throw Error("Проверьте адрес сайта."); }
    if (!host.includes(".") || host.length > 253 ||
        !host.split(".").every(part => /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(part))) {
      throw Error("Введите домен, например example.com.");
    }
    return host;
  }))];
}

function routingScript(kind, sites) {
  const vpn = "SOCKS5 127.0.0.1:19851";
  const direct = "SOCKS5 127.0.0.1:19853";
  const list = JSON.stringify(domains(sites.join("\n")));
  return `function FindProxyForURL(url, host) {
    var sites = ${list};
    host = host.toLowerCase().replace(/[.]$/, "");
    for (var i = 0; i < sites.length; i++) {
      if (host === sites[i] || dnsDomainIs(host, "." + sites[i])) return "${kind === 'only' ? vpn : direct}";
    }
    return "${kind === 'only' ? direct : vpn}";
  }`;
}

if (typeof module !== "undefined") module.exports = {domains, routingScript};
