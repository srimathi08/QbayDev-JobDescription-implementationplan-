// Qbay LinkedIn Fetch - service worker.
// One fetch at a time, started only by a recruiter click on the linkedinFetch card:
//   profile mode: open the stored profile URL in a tab, read it, read its skills page (and the certifications /
//                 projects pages when the profile shows "Show all"), close the tab
//   search mode:  open a LinkedIn people search, wait until the recruiter opens a profile, read it, close the tab
// Guardrails: one fetch at a time, at least MIN_GAP_MS between fetches, a local daily cap (Salesforce has its own),
// no background browsing, no LinkedIn API calls.

const MIN_GAP_MS = 20000;
const LOCAL_DAILY_CAP = 80;
const LOAD_TIMEOUT_MS = 25000;
const PICK_TIMEOUT_MS = 5 * 60 * 1000;

let busy = false;

const PROFILE_RE = /^https:\/\/([a-z]{2,3}\.)?(www\.)?linkedin\.com\/in\/[^/?#]+/i;
const SEARCH_RE = /^https:\/\/www\.linkedin\.com\/search\/results\/people\//i;

function sleep(ms) {
  return new Promise((r) => setTimeout(r, ms));
}

function today() {
  return new Date().toISOString().slice(0, 10);
}

async function getState() {
  return chrome.storage.local.get({ enabled: true, day: today(), count: 0, lastAt: 0, lastError: '' });
}

async function noteFetch(ok, error) {
  const s = await getState();
  const day = today();
  const count = s.day === day ? s.count : 0;
  await chrome.storage.local.set({ day, count: ok ? count + 1 : count, lastAt: Date.now(), lastError: ok ? '' : (error || '') });
}

function normaliseProfileUrl(url) {
  if (!url) return null;
  let u = url.trim();
  if (!/^https?:\/\//i.test(u)) u = 'https://' + u;
  u = u.replace(/^http:/i, 'https:');
  const m = u.match(PROFILE_RE);
  if (!m) return null;
  return m[0].replace(/^https:\/\/([a-z]{2,3}\.)?(www\.)?linkedin\.com/i, 'https://www.linkedin.com') + '/';
}

function waitForComplete(tabId, timeoutMs) {
  return new Promise((resolve, reject) => {
    let done = false;
    const timer = setTimeout(() => finish(new Error('TIMEOUT')), timeoutMs);
    function finish(err, tab) {
      if (done) return;
      done = true;
      clearTimeout(timer);
      chrome.tabs.onUpdated.removeListener(onUpdated);
      chrome.tabs.onRemoved.removeListener(onRemoved);
      if (err) reject(err); else resolve(tab);
    }
    function onUpdated(id, info, tab) {
      if (id === tabId && info.status === 'complete') finish(null, tab);
    }
    function onRemoved(id) {
      if (id === tabId) finish(new Error('CANCELLED'));
    }
    chrome.tabs.onUpdated.addListener(onUpdated);
    chrome.tabs.onRemoved.addListener(onRemoved);
    chrome.tabs.get(tabId).then((tab) => { if (tab.status === 'complete') finish(null, tab); }).catch(() => finish(new Error('CANCELLED')));
  });
}

// Search mode: resolves when the recruiter opens a /in/ profile in that tab
function waitForProfilePick(tabId, timeoutMs) {
  return new Promise((resolve, reject) => {
    let done = false;
    const timer = setTimeout(() => finish(new Error('TIMEOUT')), timeoutMs);
    function finish(err, tab) {
      if (done) return;
      done = true;
      clearTimeout(timer);
      chrome.tabs.onUpdated.removeListener(onUpdated);
      chrome.tabs.onRemoved.removeListener(onRemoved);
      if (err) reject(err); else resolve(tab);
    }
    function onUpdated(id, info, tab) {
      if (id === tabId && tab.url && PROFILE_RE.test(tab.url) && info.status === 'complete') finish(null, tab);
    }
    function onRemoved(id) {
      if (id === tabId) finish(new Error('CANCELLED'));
    }
    chrome.tabs.onUpdated.addListener(onUpdated);
    chrome.tabs.onRemoved.addListener(onRemoved);
  });
}

// After tabs.update the tab still reports the OLD page as "complete" for a moment, so wait until the
// tab is on the new URL and that page has finished loading.
function waitForUrl(tabId, urlRe, timeoutMs) {
  return new Promise((resolve, reject) => {
    let done = false;
    const timer = setTimeout(() => finish(new Error('TIMEOUT')), timeoutMs);
    function finish(err, tab) {
      if (done) return;
      done = true;
      clearTimeout(timer);
      chrome.tabs.onUpdated.removeListener(onUpdated);
      chrome.tabs.onRemoved.removeListener(onRemoved);
      if (err) reject(err); else resolve(tab);
    }
    function onUpdated(id, info, tab) {
      if (id === tabId && tab.status === 'complete' && urlRe.test(tab.url || '')) finish(null, tab);
    }
    function onRemoved(id) {
      if (id === tabId) finish(new Error('CANCELLED'));
    }
    chrome.tabs.onUpdated.addListener(onUpdated);
    chrome.tabs.onRemoved.addListener(onRemoved);
  });
}

function blockedPage(url) {
  return /linkedin\.com\/(login|authwall|checkpoint|uas\/login|signup)/i.test(url || '');
}

async function runInTab(tabId, fnName) {
  await chrome.scripting.executeScript({ target: { tabId }, files: ['li-extract.js'] });
  const [res] = await chrome.scripting.executeScript({
    target: { tabId },
    func: (name) => window[name](),
    args: [fnName]
  });
  return res ? res.result : null;
}

async function readProfile(tabId, progress) {
  progress('reading');
  await sleep(1500);
  const profile = await runInTab(tabId, '__qbayExtractProfile');
  if (!profile || (!profile.name && !profile.headline)) {
    const err = new Error('EMPTY');
    err.detail = profile && profile.pageSummary ? profile.pageSummary : 'nothing readable';
    throw err;
  }
  const base = normaliseProfileUrl(profile.profileUrl) || profile.profileUrl;

  progress('reading_skills');
  for (let attempt = 1; attempt <= 2; attempt++) {
    try {
      const arrived = waitForUrl(tabId, /\/details\/skills/i, LOAD_TIMEOUT_MS);
      await chrome.tabs.update(tabId, { url: base + 'details/skills/' });
      await arrived;
      await sleep(1500);
      const skills = await runInTab(tabId, '__qbayExtractSkills');
      if (Array.isArray(skills) && skills.length) {
        const seen = new Set(profile.skills.map((s) => s.toLowerCase()));
        skills.forEach((s) => { if (!seen.has(s.toLowerCase())) { seen.add(s.toLowerCase()); profile.skills.push(s); } });
        profile.skillsPage = 'read ' + skills.length;
        break;
      }
      profile.skillsPage = 'empty';
    } catch (e) {
      // the main profile is still useful without the full skills page; note why for the admin
      profile.skillsPage = 'failed: ' + (e && e.message ? e.message : 'unknown');
    }
  }
  // 1.2.0: full certification / project lists, only when the profile page says "Show all ..."
  if (profile.moreCertifications) {
    progress('reading_certifications');
    profile.certificationsPage = await readDetails(tabId, base, 'certifications', '__qbayExtractCertifications', profile.certifications || []);
  }
  if (profile.moreProjects) {
    progress('reading_projects');
    profile.projectsPage = await readDetails(tabId, base, 'projects', '__qbayExtractProjects', profile.projects || []);
  }
  profile.profileUrl = base;
  return profile;
}

// Opens base + details/<page>/, reads it and merges new entries (by name) into list. Returns a short note.
async function readDetails(tabId, base, page, fnName, list) {
  try {
    const arrived = waitForUrl(tabId, new RegExp('/details/' + page, 'i'), LOAD_TIMEOUT_MS);
    await chrome.tabs.update(tabId, { url: base + 'details/' + page + '/' });
    await arrived;
    await sleep(1500);
    const items = await runInTab(tabId, fnName);
    if (!Array.isArray(items) || !items.length) return 'empty';
    const seen = new Set(list.map((x) => (x.name || '').toLowerCase()));
    items.forEach((x) => {
      const k = (x.name || '').toLowerCase();
      if (k && !seen.has(k)) { seen.add(k); list.push(x); }
    });
    return 'read ' + items.length;
  } catch (e) {
    // the rest of the profile is still saved; note why for the admin
    return 'failed: ' + (e && e.message ? e.message : 'unknown');
  }
}

async function handleFetch(req, port) {
  const senderTabId = port.sender && port.sender.tab ? port.sender.tab.id : null;
  const progress = (step) => { try { port.postMessage({ type: 'PROGRESS', step }); } catch (e) { /* card closed */ } };
  const result = (payload) => { try { port.postMessage({ type: 'RESULT', ...payload }); } catch (e) { /* card closed */ } };

  const state = await getState();
  if (!state.enabled) return result({ ok: false, code: 'OFF', error: 'The Qbay LinkedIn Fetch extension is switched off.' });
  if (busy) return result({ ok: false, code: 'BUSY', error: 'Another LinkedIn fetch is running. Wait for it to finish.' });
  const count = state.day === today() ? state.count : 0;
  if (count >= LOCAL_DAILY_CAP) return result({ ok: false, code: 'LIMIT', error: 'This browser reached its daily LinkedIn fetch cap.' });

  let startUrl;
  if (req.mode === 'profile') {
    startUrl = normaliseProfileUrl(req.url);
    if (!startUrl) return result({ ok: false, code: 'NOT_FOUND', error: 'The LinkedIn URL on this candidate is not a profile link (linkedin.com/in/...).' });
  } else if (req.mode === 'search') {
    if (!SEARCH_RE.test(req.url || '')) return result({ ok: false, code: 'FAILED', error: 'Invalid LinkedIn search link.' });
    startUrl = req.url;
  } else {
    return result({ ok: false, code: 'FAILED', error: 'Unknown request.' });
  }

  busy = true;
  let tabId = null;
  try {
    const wait = state.lastAt + MIN_GAP_MS - Date.now();
    if (wait > 0) await sleep(wait);

    progress('opening');
    const tab = await chrome.tabs.create({ url: startUrl, active: true });
    tabId = tab.id;

    let loaded;
    if (req.mode === 'search') {
      progress('waiting_for_pick');
      loaded = await waitForProfilePick(tabId, PICK_TIMEOUT_MS);
    } else {
      loaded = await waitForComplete(tabId, LOAD_TIMEOUT_MS);
    }
    if (blockedPage(loaded.url)) throw new Error('LOGIN');
    if (!PROFILE_RE.test(loaded.url || '')) throw new Error('NOT_PROFILE');

    const profile = await readProfile(tabId, progress);
    progress('closing');
    await noteFetch(true);
    result({ ok: true, profile });
  } catch (e) {
    const code = e && e.message;
    const map = {
      LOGIN: ['FAILED', 'Sign in to LinkedIn in this Chrome window, then try again.'],
      NOT_PROFILE: ['NOT_FOUND', 'No LinkedIn profile was found at that link.'],
      EMPTY: ['FAILED', 'The LinkedIn page did not show a profile. LinkedIn may have changed its page; tell the Qbay admin.'],
      TIMEOUT: ['FAILED', 'LinkedIn took too long to load. Try again.'],
      CANCELLED: ['CANCELLED', 'The LinkedIn tab was closed before a profile was read.']
    };
    let [c, msg] = map[code] || ['FAILED', 'LinkedIn could not be read: ' + (code || 'unknown error')];
    if (e && e.detail) msg += ' (Seen: ' + e.detail + ')';
    await noteFetch(false, msg);
    result({ ok: false, code: c, error: msg });
  } finally {
    busy = false;
    if (tabId !== null) {
      try { await chrome.tabs.remove(tabId); } catch (e) { /* already closed */ }
    }
    if (senderTabId !== null) {
      try { await chrome.tabs.update(senderTabId, { active: true }); } catch (e) { /* gone */ }
    }
  }
}

chrome.runtime.onConnect.addListener((port) => {
  if (port.name !== 'qbay-fetch') return;
  port.onMessage.addListener((msg) => {
    if (msg && msg.type === 'FETCH') handleFetch(msg, port);
  });
});
