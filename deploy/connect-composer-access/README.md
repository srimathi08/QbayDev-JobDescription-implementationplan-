# Connect composer field access (System Administrator profile)

07-12-2026 (CM-F3). The "Send to candidate (iBRAVE Connect)" composer used in Candidate Matching > Email failed with
"No such column 'Do_Not_Contact__c' on entity 'Account'". The fields exist; ConnectConversationService (Swapna's Connect
feature, unchanged) reads them in user mode, and their field-level security is granted only through the
Connect_Recruiter permission set, which System Administrator users do not have.

This kit gives the System Administrator profile the same field access as Connect_Recruiter (Account Do_Not_Contact__c,
Email_Opt_Out__c, WhatsApp_Opt_In__c; the optional Candidate_Communication__c fields). No permission sets, no code change.

    sf project deploy start --metadata-dir deploy/connect-composer-access --target-org QbayDevJobdes
