# Qbay LinkedIn Fetch (Chrome extension)

Works with the **LinkedIn verification** card (`linkedinFetch` LWC) on a candidate Account in Salesforce.
The recruiter clicks **Fetch LinkedIn** (or **Find on LinkedIn**) on the card; this extension opens that one
LinkedIn profile in a tab, reads it, closes the tab and hands the data back to the card. Salesforce saves it and
scores it against the candidate's jobs (`LinkedInScoreJob`).

This folder is not Salesforce metadata and is never deployed to the org.

## Install (pilot)

1. Chrome → `chrome://extensions` → switch on **Developer mode**.
2. **Load unpacked** → pick this folder (`chrome-extension/qbay-linkedin-fetch`).
3. Pin the extension. Sign in to LinkedIn and to Salesforce in the same Chrome profile.
4. Open a candidate in Salesforce → the card should not show "extension is not active". If it does, refresh the page.

For rollout, publish as an **unlisted** Chrome Web Store item or force-install through Google Admin.

## Files

| File | Runs on | What it does |
| --- | --- | --- |
| `manifest.json` | – | MV3; permissions `tabs`, `scripting`, `storage`; hosts `www.linkedin.com`, `*.lightning.force.com` |
| `sf-bridge.js` | Salesforce pages | Relays PING / FETCH / PROGRESS / RESULT between the card and `background.js` |
| `background.js` | Service worker | Opens one tab, waits for the page, injects `li-extract.js`, reads the skills page (and the certifications / projects pages when the profile says "Show all"), closes the tab |
| `li-extract.js` | LinkedIn tab | Reads name, headline, location, about, experience, education, skills, licenses & certifications, projects |
| `popup.html/js` | Toolbar | On/off switch, version, fetches today, last error |

## Guardrails

- Starts only from a recruiter click on the card; one fetch at a time.
- At least 20 seconds between fetches; local cap 80 per day (Salesforce enforces its own limit, default 60, in `LinkedIn_Fetch_Setting__mdt`).
- No search-result scraping (search mode waits for the recruiter to open a profile), no LinkedIn API calls, no background browsing.
- Holds no Salesforce credentials: the card saves through Apex in the recruiter's own session.

## Risk

Reading LinkedIn pages with an extension is against LinkedIn's User Agreement (section 8.2). LinkedIn may restrict
the recruiter's LinkedIn account. Keep the daily limit low.

## When LinkedIn changes its page

Reading fails with "The LinkedIn page did not show a profile". Fix the selectors in `li-extract.js`
(sections are found by their headings: Experience, Education, Skills, About, Licenses & certifications, Projects), bump `EXTRACTOR_VERSION` and the
`version` in `manifest.json`, then reload the extension.
