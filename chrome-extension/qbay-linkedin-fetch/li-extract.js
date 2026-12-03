// Injected into the LinkedIn tab that background.js opened. Reads only what the page shows.
// LinkedIn's 2026 layout has no stable classes, ids or lists, so this reads each section's visible text,
// found by its heading (Experience, Education, Skills, About). Checked on a live profile 02-12-2026.
// When reading breaks, check the patterns below and bump EXTRACTOR_VERSION.
(() => {
  const EXTRACTOR_VERSION = '2.2';
  const MONTH = '(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*';
  // "May 2022 - Nov 2023 · 1 yr 7 mos", "2019 - Present", "Jan 2024 – Present"
  const DATE_RANGE_RE = new RegExp('((' + MONTH + '\\s+)?(19|20)\\d{2}|present)\\s*[-–]\\s*((' + MONTH + '\\s+)?(19|20)\\d{2}|present)', 'i');
  const YEAR_RE = /\b(19|20)\d{2}\b/;
  const SKILL_TABS = new Set(['skills', 'all', 'industry knowledge', 'tools & technologies', 'interpersonal skills', 'other skills', 'languages']);
  const SCHOOL_RE = /universit|college|school|institut|academy|vidyalaya|polytechnic|\biit\b|\bnit\b|campus/i;
  const LABEL_RE = /^(grade|activities and societies|skills:)/i;
  const END_RE = /^(show all|show more|more profiles for you|people also viewed|people you may know|you might like|about$|explore premium)/i;
  const SEPARATOR_RE = /^endorse$|^endorsed by|\d+\s+endorsements?$|^\d+\+? endorsements?/i;

  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const clean = (s) => (s || '').replace(/\s+/g, ' ').trim();

  function linesOf(el) {
    const out = [];
    (el ? el.innerText || '' : '').split('\n').forEach((l) => {
      const t = clean(l);
      if (t && out[out.length - 1] !== t) out.push(t);
    });
    return out;
  }

  function headingOf(sec) {
    const h = sec.querySelector('h2, h3');
    return h ? clean(h.textContent).toLowerCase() : '';
  }

  // the section whose heading starts with the title (old layout: the anchor id)
  function section(title) {
    const anchor = document.getElementById(title);
    if (anchor && anchor.closest('section')) return anchor.closest('section');
    for (const sec of document.querySelectorAll('main section, section')) {
      if (headingOf(sec).startsWith(title)) return sec;
    }
    return null;
  }

  // section text without its own heading and the "Show all ..." footer
  function bodyLines(title) {
    const sec = section(title);
    if (!sec) return [];
    const lines = linesOf(sec);
    let start = 0;
    while (start < lines.length && lines[start].toLowerCase().startsWith(title)) start++;
    const out = [];
    for (let i = start; i < lines.length; i++) {
      if (END_RE.test(lines[i])) break;
      out.push(lines[i]);
    }
    return out;
  }

  async function waitFor(fn, ms) {
    const end = Date.now() + ms;
    while (Date.now() < end) {
      const v = fn();
      if (v) return v;
      await sleep(300);
    }
    return null;
  }

  // LinkedIn 2026 scrolls inside main#workspace, not the window; scroll whatever really scrolls
  function scroller() {
    const candidates = Array.from(document.querySelectorAll('main, #workspace, [id*="workspace"]'))
      .filter((e) => e.scrollHeight > e.clientHeight + 100 && /(auto|scroll)/.test(getComputedStyle(e).overflowY));
    return candidates[0] || document.scrollingElement || document.documentElement;
  }

  async function loadLazySections() {
    const el = scroller();
    let lastHeight = 0;
    for (let i = 0; i < 25; i++) {
      el.scrollTop += Math.round(el.clientHeight * 0.9);
      window.scrollBy(0, Math.round(window.innerHeight * 0.9));
      await sleep(450);
      const atEnd = el.scrollTop + el.clientHeight >= el.scrollHeight - 5;
      if (atEnd && el.scrollHeight === lastHeight) break;
      lastHeight = el.scrollHeight;
    }
    el.scrollTop = 0;
    window.scrollTo(0, 0);
    await sleep(400);
  }

  // "(3) Sri Mathi | LinkedIn" -> "Sri Mathi"
  function nameFromTitle() {
    const parts = clean(document.title).replace(/^\(\d+\)\s*/, '').split('|');
    return parts.length > 1 ? clean(parts[0]) : '';
  }

  function nameHeading() {
    const want = nameFromTitle().toLowerCase();
    const heads = Array.from(document.querySelectorAll('main h1, main h2, h1'));
    return heads.find((h) => want && clean(h.textContent).toLowerCase() === want) || document.querySelector('main h1') || null;
  }

  // top card: name, then "· 1st" / pronouns, then headline, then location
  function readTopCard() {
    const h = nameHeading();
    const name = h ? clean(h.textContent) : nameFromTitle();
    const card = h ? h.closest('section') || h.parentElement : null;
    const lines = linesOf(card);
    const i = lines.findIndex((l) => l.toLowerCase() === name.toLowerCase());
    const rest = lines.slice(i + 1).filter((l) => !/^·/.test(l) && !/^(he|she|they)\/(him|her|them)/i.test(l) && l.length > 1);
    const headline = rest[0] && !/connections|followers|contact info/i.test(rest[0]) ? rest[0] : '';
    const loc = rest.slice(1, 4).find((l) => l.includes(',') && l.length < 80 && !/connections|followers|mutual/i.test(l)) || '';
    return { name, headline, location: loc };
  }

  // title, company · type, dates · duration, [location], [description / skills]
  function readExperience() {
    const lines = bodyLines('experience');
    const dateIdx = lines.map((l, i) => (DATE_RANGE_RE.test(l) ? i : -1)).filter((i) => i >= 0);
    const roles = [];
    let groupCompany = '';
    dateIdx.forEach((d, k) => {
      let title;
      let company;
      if (d >= 2 && lines[d - 1].includes(' · ')) {
        title = lines[d - 2];
        company = lines[d - 1].split(' · ')[0];
      } else if (d >= 1) {
        // several roles under one company: company, "Full-time · 3 yrs", title, dates
        title = lines[d - 1];
        if (d >= 3 && /·/.test(lines[d - 2]) && !DATE_RANGE_RE.test(lines[d - 2])) groupCompany = lines[d - 3];
        company = groupCompany;
      }
      const nextStart = k + 1 < dateIdx.length ? dateIdx[k + 1] - 2 : lines.length;
      const after = lines.slice(d + 1, Math.max(d + 1, nextStart));
      // "Chennai, Tamil Nadu, India · On-site" is a place; "CSS, Communication and +1 skill" is not
      const location = after.length && after[0].length < 60 && after[0].includes(',') && !/skill|\+\d/i.test(after[0]) ? after[0] : '';
      roles.push({
        title: title || '',
        company: company || '',
        dates: lines[d],
        location,
        description: after.slice(location ? 1 : 0).join(' ').slice(0, 600)
      });
    });
    return roles;
  }

  // school, degree, [dates], [Grade: ...]
  function readEducation() {
    const out = [];
    let cur = null;
    bodyLines('education').forEach((l) => {
      if (LABEL_RE.test(l)) return;
      const isSchool = SCHOOL_RE.test(l) && !YEAR_RE.test(l);
      if (!cur || isSchool) {
        cur = { school: l, degree: '', dates: '' };
        out.push(cur);
      } else if (YEAR_RE.test(l) && l.length < 40) {
        cur.dates = l;
      } else if (!cur.degree) {
        cur.degree = l;
      }
    });
    return out;
  }

  // skill, [role at company / "N endorsements"], Endorse
  function skillsFrom(lines) {
    // 03-12-2026: your own profile (and skills nobody endorsed) has no Endorse / endorsement lines, so the
    // blocks below would merge every skill into one and keep only the first. Read line by line instead.
    if (!lines.some((l) => SEPARATOR_RE.test(l))) return skillsByLine(lines);
    const out = [];
    const seen = new Set();
    let block = [];
    const take = () => {
      const s = block.find((l) => !/ at /i.test(l) && l.length <= 80 && !SKILL_TABS.has(l.toLowerCase()));
      if (s && !seen.has(s.toLowerCase())) {
        seen.add(s.toLowerCase());
        out.push(s);
      }
      block = [];
    };
    lines.forEach((l) => {
      if (SEPARATOR_RE.test(l)) take();
      else if (!SKILL_TABS.has(l.toLowerCase())) block.push(l);
    });
    take();
    return out.slice(0, 100);
  }

  // every short line is a skill, except the context lines LinkedIn prints under a skill
  // ("Salesforce Administrator at Quadrobay", "2 experiences across ...", "Passed LinkedIn Skill Assessment")
  const NOT_SKILL_RE = / at |\bexperiences? (at|across)\b|\bcompan(y|ies)\b|endorse|skill assessment|skill quiz|^add (a )?skills?$|^show (all|more)|^edit$|^demonstrate|^\d+\s/i;
  function skillsByLine(lines) {
    const out = [];
    const seen = new Set();
    lines.forEach((l) => {
      if (l.length > 60 || SKILL_TABS.has(l.toLowerCase()) || NOT_SKILL_RE.test(l) || END_RE.test(l)) return;
      if (!seen.has(l.toLowerCase())) {
        seen.add(l.toLowerCase());
        out.push(l);
      }
    });
    return out.slice(0, 100);
  }

  // ---- 1.2.0 (03-12-2026): licenses & certifications and projects, for the 10 certification points and
  // the project skills the resume score already uses.
  const CERT_NOISE_RE = /^(show credential|see credential|credential id|show all|skills:|issued|expires|no expiration|media|\d+ more)/i;
  const ISSUED_RE = /^issued\b/i;
  const ONE_DATE_RE = new RegExp('^' + MONTH + '\\s+(19|20)\\d{2}$', 'i');
  const PROJECT_NOISE_RE = /^(associated with|show project|see project|show all|other contributors|media|\d+ more)/i;

  // name, issuer, "Issued Jan 2024 · Expires Jan 2027", [Credential ID ...], [Show credential], [Skills: ...]
  function certsFrom(lines) {
    const out = [];
    const issued = lines.map((l, i) => (ISSUED_RE.test(l) ? i : -1)).filter((i) => i >= 0);
    if (issued.length) {
      issued.forEach((i) => {
        const name = i >= 2 && !CERT_NOISE_RE.test(lines[i - 2]) ? lines[i - 2] : lines[i - 1];
        const issuer = name === lines[i - 1] ? '' : lines[i - 1];
        if (name && !CERT_NOISE_RE.test(name)) out.push({ name: name.slice(0, 200), issuer: (issuer || '').slice(0, 120), dates: lines[i].slice(0, 80) });
      });
    } else {
      // no dates on any certificate: name, issuer pairs
      const clean2 = lines.filter((l) => !CERT_NOISE_RE.test(l));
      for (let i = 0; i < clean2.length; i += 2) {
        out.push({ name: clean2[i].slice(0, 200), issuer: (clean2[i + 1] || '').slice(0, 120), dates: '' });
      }
    }
    return dedupeBy(out, 'name').slice(0, 50);
  }

  // name, [dates], [Associated with ...], [description], [Skills: a · b]
  function projectsFrom(lines) {
    const isDate = (l) => DATE_RANGE_RE.test(l) || ONE_DATE_RE.test(l);
    const anchors = lines.map((l, i) => (isDate(l) && i >= 1 ? i - 1 : -1)).filter((i) => i >= 0);
    const starts = anchors.length ? anchors : (lines.length ? [0] : []);
    const out = [];
    starts.forEach((s, k) => {
      const end = k + 1 < starts.length ? starts[k + 1] : lines.length;
      const block = lines.slice(s, end);
      const name = block[0];
      if (!name || PROJECT_NOISE_RE.test(name)) return;
      const dates = block[1] && isDate(block[1]) ? block[1] : '';
      const skillsLine = block.find((l) => /^skills:/i.test(l)) || '';
      const description = block.slice(dates ? 2 : 1)
        .filter((l) => !PROJECT_NOISE_RE.test(l) && !/^skills:/i.test(l))
        .join(' ');
      out.push({
        name: name.slice(0, 200),
        dates: dates.slice(0, 80),
        description: description.slice(0, 600),
        skills: skillsLine.replace(/^skills:\s*/i, '').split(/\s*[·,]\s*/).filter((x) => x).join(', ').slice(0, 400)
      });
    });
    return dedupeBy(out, 'name').slice(0, 30);
  }

  function dedupeBy(list, key) {
    const seen = new Set();
    return list.filter((x) => {
      const k = (x[key] || '').toLowerCase();
      if (!k || seen.has(k)) return false;
      seen.add(k);
      return true;
    });
  }

  // true when the section ends with "Show all N ..." (the profile page shows only the first few)
  function hasMore(title) {
    return linesOf(section(title)).some((l) => /^show all/i.test(l));
  }

  function certLines() {
    return bodyLines('licenses');
  }

  function pageSummary() {
    const found = ['experience', 'education', 'skills', 'about'].filter((t) => section(t));
    return 'title "' + clean(document.title).slice(0, 60) + '", name heading ' + (nameHeading() ? 'yes' : 'no')
      + ', main ' + (document.querySelector('main') ? 'yes' : 'no') + ', sections [' + found.join(', ') + ']';
  }

  window.__qbayExtractProfile = async () => {
    if (document.querySelector('form.login__form') || /authwall|login/i.test(location.pathname)) return null;
    // the page is "complete" before LinkedIn draws the profile; wait for the name (max 12 s)
    await waitFor(() => nameHeading() || nameFromTitle(), 12000);
    await loadLazySections();
    await waitFor(() => section('experience') || section('education') || section('skills'), 6000);
    const top = readTopCard();
    return {
      profileUrl: location.href.split(/[?#]/)[0],
      name: top.name,
      headline: top.headline,
      location: top.location,
      about: bodyLines('about').join(' ').slice(0, 2000),
      experience: readExperience(),
      education: readEducation(),
      skills: skillsFrom(bodyLines('skills')),
      certifications: certsFrom(certLines()),
      projects: projectsFrom(bodyLines('projects')),
      moreCertifications: hasMore('licenses'),
      moreProjects: hasMore('projects'),
      pageSummary: pageSummary(),
      extractorVersion: EXTRACTOR_VERSION
    };
  };

  // details/skills/ page: everything in main up to "More profiles for you"
  window.__qbayExtractSkills = async () => {
    await waitFor(() => /endorse/i.test((document.querySelector('main') || {}).innerText || ''), 8000);
    await loadLazySections();
    const lines = [];
    for (const l of linesOf(document.querySelector('main'))) {
      if (/^(more profiles for you|people also viewed|show more)$/i.test(l)) break;
      lines.push(l);
    }
    return skillsFrom(lines);
  };

  // details/certifications/ and details/projects/ pages: the full lists, without the page heading
  function detailLines(headingRe) {
    const lines = [];
    for (const l of linesOf(document.querySelector('main'))) {
      if (/^(more profiles for you|people also viewed|people you may know)$/i.test(l)) break;
      if (!headingRe.test(l)) lines.push(l);
    }
    return lines;
  }

  window.__qbayExtractCertifications = async () => {
    await waitFor(() => ISSUED_RE.test((document.querySelector('main') || {}).innerText || '') || null, 6000);
    await loadLazySections();
    return certsFrom(detailLines(/^licenses (&|and) certifications$/i));
  };

  window.__qbayExtractProjects = async () => {
    await sleep(1500);
    await loadLazySections();
    return projectsFrom(detailLines(/^projects$/i));
  };
})();
