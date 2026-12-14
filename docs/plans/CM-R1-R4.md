# CM-R1 to CM-R4 (approved by Srimathi 14-12-2026 10:40 IST: "Approve CM-R1, CM-R2, CM-R3 and CM-R4 and deploy to the QbayDev sandbox")

Code is being written in the cloud session and pushed to main as one commit per item. The PC session only
needs to pull, validate (check-only, RunSpecifiedTests CmWorkspaceControllerTest + CmChatterControllerTest), deploy, and add CHANGELOG rows.

- CM-R1: remove our embedding of the Candidate Communication Timeline ("Conversation" card) from candidateMatching360.
  Do NOT edit candidateConversationTimeline / candidateSendMessage. Activity and Chatter card takes the full width.
- CM-R2: Candidate 360 cards: equal height per grid row (align-items: stretch), long cards (Skills, Experience,
  Activity) capped with a "Show all" toggle, wide cards on their own row. CSS + 360 template only.
- CM-R3: cmRelatedLists: load each layout related list's records separately (one bad column cannot blank the others),
  fall back to the Name/Id column when a list's columns fail, show the first 3 rows with a count, show the error text.
- CM-R4: drawer Activity adds an "Emails" part (EmailMessage for Lead / Account / Opportunity, newest 10) and labels
  Tasks with TaskSubtype Email as "Email"; Chatter on Leads (CmChatterController FEED_OBJECTS + CmWorkspaceController.postFeed)
  only if Lead feed tracking is on in QbayDev - check first, do not change Setup.
