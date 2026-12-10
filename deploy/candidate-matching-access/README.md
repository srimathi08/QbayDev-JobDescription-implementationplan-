# Candidate Matching - tab and class access (03-12-2026)

Gives the System Administrator and Qbay Admin profiles the Candidate Matching tab (Default On) and access to
CandidateMatchingController. No permission sets. Deploy after the main build:

    sf project deploy start --metadata-dir deploy/candidate-matching-access --target-org QbayDevJobdes

07-12-2026 (CM-02): also CmWorkspaceController (Accounts / Opportunities / Leads / Service requests workspaces).
07-12-2026 (CM-03): also CmLeadConvertController (lead conversion).
07-12-2026 (CM-LI): also CmLinkedInCheckController (LinkedIn check list and bulk score on click).
07-12-2026 (CM-F7): also CmSearchController (Overview search across jobs and candidates).
08-12-2026 (CM-F10/F11): also CmSowController (job counts, SOW in Job 360).
10-12-2026: also CmChatterController (drawer Chatter, row 95) and CmLeadConvertListController + Visualforce page CmLeadConvertList (Leads list button, row 100).
