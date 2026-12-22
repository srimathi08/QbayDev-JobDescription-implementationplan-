/**
 * 22-12-2026 (QA SM-L-020 / NEW-22): Job_Match__c rows of a deleted job or person.
 * Both lookups are "clear the value" on delete, so the rows stayed behind with no job or no person.
 * - The Opportunity and Account triggers delete them with the record (up to what the transaction allows).
 * - This batch removes any that are left (for example after a mass delete); it can be scheduled nightly.
 *   Database.executeBatch(new JobMatchCleanup(), 2000);
 *   System.schedule('Job match cleanup', '0 30 1 * * ?', new JobMatchCleanup());
 */
public with sharing class JobMatchCleanup implements Database.Batchable<SObject>, Schedulable {

    /** Called before Opportunities are deleted. */
    public static void forJobs(Set<Id> jobIds) {
        if (jobIds == null || jobIds.isEmpty()) return;
        Integer room = roomLeft();
        if (room <= 0) return;
        deleteRows([SELECT Id FROM Job_Match__c WHERE Opportunity_Name__c IN :jobIds LIMIT :room]);
    }

    /** Called before Accounts (candidates, employees, contractors) are deleted. */
    public static void forPeople(Set<Id> accountIds) {
        if (accountIds == null || accountIds.isEmpty()) return;
        Integer room = roomLeft();
        if (room <= 0) return;
        deleteRows([SELECT Id FROM Job_Match__c WHERE Candidate_Name__c IN :accountIds LIMIT :room]);
    }

    /** Leave room for the delete itself and other triggers; what does not fit is removed by the batch. */
    @TestVisible
    static Integer roomLeft() {
        return Math.min(5000, Limits.getLimitDmlRows() - Limits.getDmlRows() - 1000);
    }

    static void deleteRows(List<Job_Match__c> rows) {
        if (rows.isEmpty()) return;
        // a failed cleanup must never stop the user's delete
        Database.delete(rows, false);
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator([SELECT Id FROM Job_Match__c WHERE Opportunity_Name__c = null OR Candidate_Name__c = null]);
    }

    public void execute(Database.BatchableContext bc, List<Job_Match__c> scope) {
        Database.delete(scope, false);
    }

    public void finish(Database.BatchableContext bc) {}

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new JobMatchCleanup(), 2000);
    }
}
