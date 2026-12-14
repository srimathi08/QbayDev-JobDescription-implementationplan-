# CM-R1 to CM-R4

Approved by Srimathi on 14-12-2026 at 10:40 IST: "Approve CM-R1, CM-R2, CM-R3 and CM-R4 and deploy to the QbayDev sandbox".
Build all four on the PC: one commit per item on main, a CHANGELOG row each, then validate and deploy.
Touch only what each item needs. None of the four may add Einstein calls.

## CM-R1: remove the Conversation card from Candidate 360

- In candidateMatching360.html, remove the card titled "Conversation" ("emails, WhatsApp and replies with this
  candidate"). It wraps `<c-candidate-conversation-timeline>`. Also remove any refresh code that only served that
  card (refreshConversation).
- Leave the "Send email" button and `<c-candidate-send-message>` in place. If its `onmessagesent` only refreshed
  the timeline, drop just that handler.
- Do NOT edit candidateConversationTimeline or candidateSendMessage. Those components belong to the team that
  built the communication timeline.
- The "Activity and Chatter" card now takes the full row (is-wide or span all columns).

## CM-R2: Candidate 360 cards are different sizes

Cause: `.cm360-grid` is a 3-column grid (2 columns below 80em) with `align-items: start`, so each card is only as
tall as its content. Short cards (Education) sit next to tall ones (Skills, with 30 chips), and some cards span
2 columns, which leaves gaps and uneven rows.

Fix, in candidateMatching360 CSS and template only:
- `align-items: stretch`, so cards in the same row have the same height.
- Cap long cards at about 10 lines with their own "Show all" / "Show less" toggle: Skills, Experience, and the
  Activity and Chatter list.
- Wide cards (job fit, Activity and Chatter) each take a full row (`grid-column: 1 / -1`).
- Check at 100% and 125% zoom, and on phone width.

## CM-R3: drawer Related tab shows records, at least 2 per list (Accounts, Opportunities, Leads)

Symptom in Srimathi's screenshot (Account Arun Kumar): the page-layout lists (Project Experiences, Employee
Skills, Certifications, Presented Candidates, Interviews, Feedbacks, Accounts (Referred By)) show only a title and
View all, with no count and no rows. The Apex "Recruiting" part below them works.

In cmRelatedLists, `getRelatedListRecordsBatch` gives no 200 result for those lists, and `records.error` is never
shown. Find the exact reason in the browser console or the UI API response first. Then:
- Load each list's records separately (or handle each failed result on its own), so one bad column can't blank
  the other lists.
- If a list's columns fail, retry that list with only its name field / Id.
- Show the first 3 rows (ROWS = 3) and a count ("3 of 12").
- Show the error text when a list still fails, instead of a blank list.
- This is the same component for Leads, Accounts and Opportunities.

## CM-R4: Activity email history and Chatter on Leads

- **Activity (CmWorkspaceController.getRelated, cmRecordWorkspace drawer):** add an "Emails" part listing the newest
  10 EmailMessage records for the record. Use RelatedToId for Account and Opportunity. For Lead use
  EmailMessageRelation, where RelationId is the Lead. Show subject, to address, date and incoming/outgoing.
  Clicking one opens the EmailMessage.
- Tasks with TaskSubtype = 'Email' show as "Email" instead of "Task".
- Run in user mode, and add tests.
- **Chatter on Leads:** first check whether Chatter feed tracking is on for Lead in QbayDev. If it is on, add Lead to
  CmChatterController.FEED_OBJECTS and allow Lead in CmWorkspaceController.postFeed, with tests. If it is off, do
  NOT change Setup. Report it so Srimathi can decide.

## Deploy

Validate check-only with RunSpecifiedTests (CmWorkspaceControllerTest, CmChatterControllerTest, plus the tests
for any class changed), then quick deploy. Report the commits, deploy ID, and what to test on screen.
