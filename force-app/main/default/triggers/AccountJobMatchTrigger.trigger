/* 22-12-2026 (QA SM-L-020): a deleted candidate / employee / contractor takes their Job_Match__c rows with it. */
trigger AccountJobMatchTrigger on Account (before delete) {
    JobMatchCleanup.forPeople(Trigger.oldMap.keySet());
}
