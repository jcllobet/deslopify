const COLORS = {
  orange: "#f27405",
  red: "#f03842",
  amber: "#e09e0a",
  purple: "#8f52eb",
  blue: "#2980f5",
};

const enabledEl = document.getElementById("enabled");
const statsEl = document.getElementById("stats");
const swatchesEl = document.getElementById("swatches");
const bridgeDot = document.getElementById("bridgeDot");
const bridgeLabel = document.getElementById("bridgeLabel");
const logoEl = document.getElementById("logo");

let currentColor = "orange";

function renderSwatches() {
  swatchesEl.innerHTML = "";
  for (const [name, hex] of Object.entries(COLORS)) {
    const btn = document.createElement("button");
    btn.className = "swatch" + (name === currentColor ? " active" : "");
    btn.style.background = hex;
    btn.title = name[0].toUpperCase() + name.slice(1);
    btn.onclick = async () => {
      currentColor = name;
      logoEl.style.background = hex;
      renderSwatches();
      await chrome.storage.local.set({ color: name });
    };
    swatchesEl.appendChild(btn);
  }
}

async function init() {
  const stored = await chrome.storage.local.get({ enabled: true, color: "orange" });
  enabledEl.checked = stored.enabled !== false;
  currentColor = stored.color || "orange";
  logoEl.style.background = COLORS[currentColor] || COLORS.orange;
  renderSwatches();

  enabledEl.onchange = async () => {
    await chrome.storage.local.set({ enabled: enabledEl.checked });
    updateBridge(enabledEl.checked);
  };

  updateBridge(enabledEl.checked);

  const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
  if (tab?.id) {
    chrome.tabs.sendMessage(tab.id, { type: "getStats" }, (res) => {
      if (chrome.runtime.lastError || !res) {
        statsEl.textContent = "Reload this tab to scan.";
        return;
      }
      if (!enabledEl.checked) {
        statsEl.textContent = "Paused in Chrome.";
        return;
      }
      statsEl.innerHTML = `<strong>${res.phrases}</strong> slop phrase${res.phrases === 1 ? "" : "s"} · <strong>${res.passages}</strong> AI-style passage${res.passages === 1 ? "" : "s"}`;
    });
  }
}

function updateBridge(active) {
  chrome.runtime.sendMessage({ type: "heartbeat", active }, (res) => {
    if (res?.connected) {
      bridgeDot.classList.add("on");
      bridgeLabel.textContent = active
        ? "Mac app paused in Chrome · Claude ready"
        : "Mac app active in Chrome";
    } else {
      bridgeDot.classList.remove("on");
      bridgeLabel.textContent = "Standalone mode (Mac app not running)";
    }
  });
}

init();
