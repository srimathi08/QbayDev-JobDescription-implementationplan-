/* Interview booking rules (30-11-2026): defaults, reschedule history, duplicate and double-booking checks. See InterviewService. */
trigger InterviewTrigger on Interview__c (before insert, before update) {
    InterviewService.beforeSave(Trigger.new, Trigger.isUpdate ? Trigger.oldMap : null);
}
