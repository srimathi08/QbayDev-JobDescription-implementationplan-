/* Matching runs when Generate_Match__c is set to 'Generate Match' (new, or changed to it).
   One background job for all such opportunities in the save (27-11-2026).
   22-12-2026 (QA SM-L-020): a deleted job takes its Job_Match__c rows with it. */
trigger OpportunityTrigger on Opportunity (after insert, after update, before delete) {
    if (Trigger.isDelete) {
        JobMatchCleanup.forJobs(Trigger.oldMap.keySet());
        return;
    }
    List<Id> ids = new List<Id>();
    for (Opportunity opp : Trigger.new) {
        if (
            opp.Generate_Match__c == 'Generate Match' &&
            (Trigger.isInsert || Trigger.oldMap.get(opp.Id).Generate_Match__c != 'Generate Match')
        ) {
            ids.add(opp.Id);
        }
    }
    if (!ids.isEmpty()) JobMatchJob.enqueueJobs(ids);
}
