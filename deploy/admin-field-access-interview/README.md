System Administrator and Qbay Admin profile access to the new Interview__c fields (30-11-2026):
Original_Date_Time__c and Reschedule_Count__c read-only (set automatically), Reschedule_Reason__c, Rescheduled_By__c and Stage_Reason__c read/edit.
No permission set is used: all users of this org are System Administrator or Qbay Admin.
This kit is included in the combined interview + upload package; deploy it on its own only if the fields are already in the org:
sf project deploy start --metadata-dir deploy/admin-field-access-interview --target-org QbayDevJobdes
