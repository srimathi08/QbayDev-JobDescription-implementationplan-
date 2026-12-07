/**
 * CM-LI (07-12-2026): bulk LinkedIn score from the Candidate Matching LinkedIn check (explicit click, max 50).
 * One candidate per run with the existing LinkedInScoreJob.run logic, then the next candidate is chained,
 * so prompt calls go one candidate at a time.
 */
public with sharing class CmLinkedInBulkScoreJob implements Queueable, Database.AllowsCallouts {

    @TestVisible static Boolean failForTest = false;
    final List<Id> accountIds;

    public CmLinkedInBulkScoreJob(List<Id> accountIds) {
        this.accountIds = accountIds == null ? new List<Id>() : accountIds;
    }

    public void execute(QueueableContext ctx) {
        if (accountIds.isEmpty()) return;
        Id current = accountIds[0];
        List<Id> rest = new List<Id>();
        for (Integer i = 1; i < accountIds.size(); i++) rest.add(accountIds[i]);
        try {
            if (failForTest) throw new LinkedInBulkException('test failure');
            LinkedInScoreJob.run(current);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmLinkedInBulkScoreJob', 'execute');
        }
        // chained jobs cannot run inside a test
        if (!rest.isEmpty() && !Test.isRunningTest()) System.enqueueJob(new CmLinkedInBulkScoreJob(rest));
    }
    public class LinkedInBulkException extends Exception {}
}
