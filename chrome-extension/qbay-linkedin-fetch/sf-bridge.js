// Runs on Salesforce Lightning pages. Passes messages between the linkedinFetch card (page) and background.js.
// Only messages tagged by the card, from this same origin, are handled.
(() => {
  const FROM_CARD = 'qbay-linkedin-card';
  const FROM_EXT = 'qbay-linkedin-ext';

  function reply(requestId, type, payload) {
    window.postMessage({ source: FROM_EXT, requestId, type, ...payload }, window.location.origin);
  }

  window.addEventListener('message', (event) => {
    if (event.origin !== window.location.origin) return;
    const data = event.data;
    if (!data || data.source !== FROM_CARD || typeof data.requestId !== 'string') return;

    if (data.type === 'PING') {
      chrome.storage.local.get({ enabled: true }, ({ enabled }) => {
        if (enabled) reply(data.requestId, 'PONG', { version: chrome.runtime.getManifest().version });
      });
      return;
    }

    if (data.type === 'FETCH') {
      let port;
      try {
        port = chrome.runtime.connect({ name: 'qbay-fetch' });
      } catch (e) {
        reply(data.requestId, 'RESULT', { ok: false, code: 'FAILED', error: 'The extension was updated. Reload this page and try again.' });
        return;
      }
      port.onMessage.addListener((msg) => {
        if (msg.type === 'PROGRESS') reply(data.requestId, 'PROGRESS', { step: msg.step });
        if (msg.type === 'RESULT') {
          reply(data.requestId, 'RESULT', msg);
          port.disconnect();
        }
      });
      port.postMessage({ type: 'FETCH', mode: data.mode, url: data.url, accountId: data.accountId });
    }
  });
})();
