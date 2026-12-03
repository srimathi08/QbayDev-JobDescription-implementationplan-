# Match Center (03-12-2026)

Metadata-API kit for the Match Center build. Validated check-only in QbayDev as `0Afe1000002T2gRCAS`
(MatchCenterControllerTest 5/5, MatchCenterController 87% covered). **Deployed 03-12-2026** (quick deploy). No Lightning page changes, by decision.

Contents: MatchCenterController (+ test), qbayMatchCenter LWC, Job_Match__c Final_Score__c / Reviewed_On__c /
Reviewed_By__c, Hiring_Checklist_Item__c, Hiring_Checklist_Step__mdt + 17 step records, Match_Center tab,
Q_Sales app (adds the Match Center tab after Opportunities), Admin and Qbay Admin access (only the new entries).

Deploy after go-ahead (quick deploy while the validation is fresh, about 10 days):

    sf project deploy quick --job-id 0Afe1000002T2gRCAS -o QbayDevJobdes

or again in full:

    sf project deploy start --metadata-dir deploy/match-center -o QbayDevJobdes --test-level RunSpecifiedTests --tests MatchCenterControllerTest

Not in this kit (needs approval, plan step 6): placing qbayMatchCenter on the candidate / client Account pages and the
job page, and removing the LinkedIn card and the Candidate Matches tab there. Until then the component can be added
to any page from Lightning App Builder ("Qbay Match Center").
