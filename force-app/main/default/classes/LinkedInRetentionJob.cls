/**
 * LinkedIn fetch (02-12-2026): clears LinkedIn data older than LinkedIn_Fetch_Setting.Default Retention_Months__c
 * (default 12) from candidates and from their Job_Match__c LinkedIn/verdict fields.
 * Resume data and resume scores are never touched.
 *
 * Schedule once (Developer Console / Anonymous Apex):
 *   System.schedule('LinkedIn retention nightly', '0 0 2 * * ?', new LinkedInRetentionJob());
 */
public with sharing class LinkedInRetentionJob implements Database.Batchable<SObject>, Schedulable {

    public void execute(SchedulableContext ctx) {
        // Fix 3 (14-12-2026): failures are written to Error_Log instead of failing silently
        try {
            Database.executeBatch(new LinkedInRetentionJob(), 200);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'LinkedInRetentionJob', 'execute(Schedulable)');
        }
    }

    public static Integer retentionMonths() {
        LinkedIn_Fetch_Setting__mdt s = LinkedIn_Fetch_Setting__mdt.getInstance('Default');
        return (s == null || s.Retention_Months__c == null || s.Retention_Months__c < 1) ? 12 : s.Retention_Months__c.intValue();
    }

    public Database.QueryLocator start(Database.BatchableContext ctx) {
        Datetime cutoff = Datetime.now().addMonths(-retentionMonths());
        return Database.getQueryLocator([
            SELECT Id FROM Account WHERE LinkedIn_Captured_On__c != null AND LinkedIn_Captured_On__c < :cutoff
        ]);
    }

    public void execute(Database.BatchableContext ctx, List<Account> scope) {
        try {
            clear(new Map<Id, Account>(scope).keySet());
        } catch (Exception e) {
            UtilityClass.createElog(e, 'LinkedInRetentionJob', 'execute(Batch)');
        }
    }

    public void finish(Database.BatchableContext ctx) {}

    public static void clear(Set<Id> accountIds) {
        List<Account> accs = new List<Account>();
        for (Id id : accountIds) {
            accs.add(new Account(Id = id, LinkedIn_Headline__c = null, LinkedIn_Experience__c = null,
                LinkedIn_Education__c = null, LinkedIn_Skills__c = null, LinkedIn_Profile_Json__c = null,
                LinkedIn_Certifications__c = null, LinkedIn_Projects__c = null, LinkedIn_About__c = null, LinkedIn_Location__c = null,
                LinkedIn_Data_Hash__c = null, LinkedIn_Captured_On__c = null, LinkedIn_Captured_By__c = null,
                LinkedIn_Status__c = 'Not captured'));
        }
        List<Job_Match__c> matches = new List<Job_Match__c>();
        for (Job_Match__c m : [SELECT Id FROM Job_Match__c WHERE Candidate_Name__c IN :accountIds AND LinkedIn_Scored_On__c != null]) {
            matches.add(new Job_Match__c(Id = m.Id, LinkedIn_Quick_Fit__c = null, LinkedIn_AI_Fit__c = null,
                LinkedIn_Match_Score__c = null, Verified_Score__c = null, Score_Verdict__c = null,
                Verdict_Reasons__c = null, LinkedIn_Scored_On__c = null));
        }
        List<Database.SaveResult> results = new List<Database.SaveResult>();
        results.addAll(Database.update(accs, false));
        results.addAll(Database.update(matches, false));
        // records that could not be cleared: one log entry with the first errors (no log per record)
        List<String> failed = new List<String>();
        for (Database.SaveResult r : results) {
            if (!r.isSuccess() && failed.size() < 20) failed.add(r.getId() + ': ' + r.getErrors()[0].getMessage());
        }
        if (!failed.isEmpty()) {
            UtilityClass.createElog(new RetentionException(failed.size() + ' record(s) could not be cleared: ' + String.join(failed, '; ')),
                'LinkedInRetentionJob', 'clear');
        }
    }

    public class RetentionException extends Exception {}
}