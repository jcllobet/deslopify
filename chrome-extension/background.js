const BRIDGE_URL = "http://127.0.0.1:47821";
const ALARM_NAME = "deslopify-heartbeat";

const DEFAULTS = { enabled: true, color: "orange" };

async function getSettings() {
  const stored = await chrome.storage.local.get(DEFAULTS);
  return { enabled: stored.enabled !== false, color: stored.color || "orange" };
}

async function sendHeartbeat(overrideEnabled) {
  const settings = await getSettings();
  const active = overrideEnabled !== undefined ? overrideEnabled : settings.enabled;
  try {
    const res = await fetch(`${BRIDGE_URL}/heartbeat`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Deslopify": "1" },
      body: JSON.stringify({ active, source: "chrome-extension" }),
    });
    return res.ok;
  } catch {
    return false;
  }
}

async function ensureAlarm() {
  const existing = await chrome.alarms.get(ALARM_NAME);
  if (!existing) {
    chrome.alarms.create(ALARM_NAME, { periodInMinutes: 0.25 });
  }
}

chrome.runtime.onInstalled.addListener(async () => {
  await ensureAlarm();
  await sendHeartbeat();
});

chrome.runtime.onStartup.addListener(async () => {
  await ensureAlarm();
  await sendHeartbeat();
});

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === ALARM_NAME) sendHeartbeat();
});

chrome.tabs.onActivated.addListener(() => {
  sendHeartbeat();
});

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === "local" && changes.enabled) {
    sendHeartbeat(changes.enabled.newValue);
  }
});

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (msg.type === "heartbeat") {
    sendHeartbeat(msg.active).then((connected) => sendResponse({ connected }));
    return true;
  }
  if (msg.type === "ignorePhrase") {
    fetch(`${BRIDGE_URL}/ignore`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Deslopify": "1" },
      body: JSON.stringify({ phrase: msg.phrase }),
    })
      .then(async (res) => sendResponse({ ok: res.ok }))
      .catch(() => sendResponse({ ok: false }));
    return true;
  }
  if (msg.type === "getIgnored") {
    fetch(`${BRIDGE_URL}/ignored`, { headers: { "X-Deslopify": "1" } })
      .then((r) => r.json())
      .then((data) => sendResponse({ ignored: data.ignored || [] }))
      .catch(() => sendResponse({ ignored: [] }));
    return true;
  }
  if (msg.type === "rewrite") {
    fetch(`${BRIDGE_URL}/rewrite`, {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-Deslopify": "1" },
      body: JSON.stringify({
        text: msg.text,
        scope: msg.scope || "sentence",
        flaggedPhrases: msg.flaggedPhrases || [],
        surroundingContext: msg.surroundingContext || null,
      }),
    })
      .then(async (res) => {
        const data = await res.json().catch(() => ({}));
        if (!res.ok) {
          sendResponse({ ok: false, error: data.error || `HTTP ${res.status}` });
        } else {
          sendResponse({ ok: true, text: data.text, reason: data.reason || null });
        }
      })
      .catch(() => {
        sendResponse({
          ok: false,
          error: "Deslopify macOS app is not running. Launch Deslopify.app for Claude rewrites.",
        });
      });
    return true;
  }
});
