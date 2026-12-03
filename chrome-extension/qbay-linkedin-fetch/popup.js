const today = new Date().toISOString().slice(0, 10);

chrome.storage.local.get({ enabled: true, day: today, count: 0, lastError: '' }, (s) => {
  document.getElementById('version').textContent = chrome.runtime.getManifest().version;
  document.getElementById('count').textContent = s.day === today ? s.count : 0;
  document.getElementById('enabled').checked = s.enabled;
  document.getElementById('error').textContent = s.lastError ? 'Last error: ' + s.lastError : '';
});

document.getElementById('enabled').addEventListener('change', (e) => {
  chrome.storage.local.set({ enabled: e.target.checked });
});
