# LinkedIn verification – deploy notes (02-12-2026)

Status: **deployed to QbayDev 02-12-2026 (0Afe1000002SbwLCAS, validated 0Afe1000002SbjRCAS, 19/19 tests).** Qbay_Profile_Compare was activated (version 1) right after and checked with one live call.
Test guide and test cases: `docs/LinkedIn-Score-Check-Test-Guide.docx (and .pdf)`.

## What is in it

| Type | Components |
| --- | --- |
| New Account fields | LinkedIn_Consent__c, LinkedIn_Status__c, LinkedIn_Headline__c, LinkedIn_Skills__c, LinkedIn_Experience__c, LinkedIn_Education__c, LinkedIn_Profile_Json__c, LinkedIn_Data_Hash__c, LinkedIn_Captured_On__c, LinkedIn_Captured_By__c |
| New Job_Match__c fields | LinkedIn_Quick_Fit__c, LinkedIn_AI_Fit__c, LinkedIn_Match_Score__c, LinkedIn_Scored_On__c, Verified_Score__c, Score_Gap__c, Score_Verdict__c, Verdict_Reasons__c |
| New settings | LinkedIn_Fetch_Setting__mdt + record Default (Enabled, Daily limit 60, Retention 12 months) |
| New prompt template | Qbay_Profile_Compare |
| New Apex | LinkedInFetchController, LinkedInProfileMapper, LinkedInScoreJob, LinkedInRetentionJob + 3 test classes |
| New LWC | linkedinFetch (card "LinkedIn verification") |
| Changed (approved) | JobMatchController + opportunityMatches: verdict pill and Resume / LinkedIn / Verified line (additive only) |
| Changed (approved) | Account_Record_Page1 (Candidates page in Q_Sales): linkedinFetch card added to the right sidebar |
| Changed (approved) | Admin and Qbay Admin profiles: only the entries in `deploy/admin-field-access-linkedin` |

## Deploy (after go-ahead)

Deploy the validated package with
`sf project deploy quick --job-id 0Afe1000002SbjRCAS --target-org QbayDevJobdes`
(valid for 10 days, and only while nothing in these components changes in the org). Otherwise validate again.

Note: Account_Record_Page1 and opportunityMatches are deployed as the repo versions. If someone edited them
in the org after the last sync, retrieve them first.

## After the deploy

1. ~~Activate Qbay_Profile_Compare~~ done 02-12 (activeVersionIdentifier in the metadata).
2. Schedule the retention job once (Developer Console → Execute Anonymous):
   `System.schedule('LinkedIn retention nightly', '0 0 2 * * ?', new LinkedInRetentionJob());`
3. Install the Chrome extension for the pilot recruiters: see `chrome-extension/qbay-linkedin-fetch/README.md` (Load unpacked).
4. Smoke test: open a candidate → tick consent → **Fetch LinkedIn** → the scores table fills within about a minute →
   open the candidate's job → Matches list shows the verdict pill.

## Not verified yet

- The Chrome extension has not been run in a browser.
- Messages between the Salesforce card and the extension (window.postMessage under Lightning Web Security) are untested in a real org.
- LinkedIn page selectors in `li-extract.js` need checking against live profiles.
