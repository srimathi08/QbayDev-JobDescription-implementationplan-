System Administrator and Qbay Admin profile access for LinkedIn verification (02-12-2026):
Account: LinkedIn_Consent__c, LinkedIn_Education__c, LinkedIn_Experience__c, LinkedIn_Headline__c, LinkedIn_Skills__c, LinkedIn_Status__c read/edit;
LinkedIn_Captured_By__c, LinkedIn_Captured_On__c, LinkedIn_Data_Hash__c, LinkedIn_Profile_Json__c read-only (set by Apex).
Job_Match__c: LinkedIn_AI_Fit__c, LinkedIn_Match_Score__c, LinkedIn_Quick_Fit__c, LinkedIn_Scored_On__c, Score_Gap__c, Score_Verdict__c, Verdict_Reasons__c, Verified_Score__c read-only.
Apex class access: LinkedInFetchController.
No permission set is used: all users of this org are System Administrator or Qbay Admin.
Deploy only after the fields and LinkedInFetchController are in the org:
sf project deploy start --metadata-dir deploy/admin-field-access-linkedin --target-org QbayDevJobdes
