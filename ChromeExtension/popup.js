const form = document.querySelector("form");
const field = form.querySelector("input");
const current = document.querySelector("#current");
const list = document.querySelector("ul");
const result = document.querySelector("output");
const statusLabel = document.querySelector("#status");
let kind = "all";
let sites = [];
let disabled = new Set();
let host = "";
let revision = 0;

function render() {
  const selected = document.querySelector(`input[value="${kind}"]`);
  selected.checked = true;
  const included = sites.includes(host);
  current.hidden = !host || (included && !disabled.has(host));
  current.querySelector("strong").textContent = included ? "Включить" : "+ Добавить";
  document.querySelector("#host").textContent = host;
  const active = sites.length - disabled.size;
  document.querySelector("#hint").textContent = {
    all: "Все сайты через VPN, независимо от списка",
    only: active ? "VPN только для отмеченных сайтов" : "Нет активных сайтов — всё напрямую",
    except: active ? "Отмеченные сайты идут напрямую" : "Нет исключений — всё через VPN"
  }[kind];

  const focusSite = document.activeElement.dataset.site;
  list.replaceChildren(...sites.map(site => {
    const row = document.createElement("li");
    const label = document.createElement("label");
    const name = document.createElement("bdi");
    name.textContent = name.title = site;
    const toggle = document.createElement("input");
    toggle.type = "checkbox";
    toggle.dataset.site = site;
    toggle.setAttribute("role", "switch");
    toggle.checked = !disabled.has(site);
    toggle.onchange = () => {
      if (toggle.checked) disabled.delete(site);
      else disabled.add(site);
      save();
    };
    const remove = document.createElement("button");
    remove.textContent = "×";
    remove.title = "Удалить " + site;
    remove.setAttribute("aria-label", remove.title);
    remove.onclick = () => {
      sites = sites.filter(value => value !== site);
      disabled.delete(site);
      save();
    };
    label.append(name, toggle);
    row.append(label, remove);
    return row;
  }));
  if (focusSite) list.children[sites.indexOf(focusSite)]?.querySelector("input").focus({preventScroll:true});
}

async function load() {
  const stored = await chrome.storage.local.get(["kind", "sites", "disabledSites"]);
  kind = ["only", "except"].includes(stored.kind) ? stored.kind : "all";
  sites = stored.sites || [];
  disabled = new Set(stored.disabledSites || []);
  render();
}

async function save() {
  const id = ++revision;
  result.textContent = "";
  render();
  try {
    await chrome.storage.local.set({kind, sites, disabledSites: [...disabled]});
  } catch {
    if (revision !== id) return;
    result.textContent = "Не удалось сохранить правила.";
    document.body.inert = true;
    try {
      await load();
      document.body.inert = false;
    } catch {
      result.textContent = "Не удалось восстановить правила. Откройте панель заново.";
    }
  }
}

function add(values) {
  const updated = [...new Set([...values, ...sites])];
  if (updated.length > 200) throw Error("Допустимо до 200 сайтов.");
  sites = updated;
  values.forEach(site => disabled.delete(site));
  save();
  list.scrollTop = 0;
}

async function init() {
  document.body.inert = true;
  try {
    const [tab] = await chrome.tabs.query({active:true, currentWindow:true});
    const url = new URL(tab.url);
    if (["http:", "https:"].includes(url.protocol)) host = domains(url.hostname)[0];
  } catch {
    // Chrome hides the URL on restricted tabs. Manual entry remains available.
    host = "";
  }
  try {
    await load();
    document.querySelector("nav").onchange = event => {
      kind = event.target.value;
      save();
    };
    current.onclick = () => {
      try { add([host]); } catch (error) { result.textContent = error.message; }
    };
    form.onsubmit = event => {
      event.preventDefault();
      try {
        const values = domains(field.value);
        if (!values.length) throw Error("Введите домен.");
        add(values);
        field.value = "";
      } catch (error) { result.textContent = error.message; }
    };
    document.body.inert = false;
  } catch {
    result.textContent = "Не удалось загрузить правила.";
  }
}

async function refresh() {
  const status = await chrome.runtime.sendMessage("state").catch(() => "offline");
  statusLabel.dataset.mode = status;
  statusLabel.textContent = {
    direct:"Напрямую", vpn:"VPN включён", system:"Системный режим", offline:"Нет связи", blocked:"Прокси заблокирован"
  }[status] || "Ошибка VPN";
}
init();
refresh();
setInterval(refresh, 1200);
