System Administrator and Qbay Admin profile access for the LinkedIn fetch 1.2.0 fields (03-12-2026):
Account: LinkedIn_About__c, LinkedIn_Certifications__c, LinkedIn_Location__c, LinkedIn_Projects__c read/edit
(same as the other LinkedIn data fields). No permission set is used.
Deploy only after the fields are in the org:
sf project deploy start --metadata-dir deploy/admin-field-access-linkedin-2 --target-org QbayDevJobdes