/**
 * Nightly matching refresh (27-11-2026): quick fit for every open job of the last 90 days against everyone,
 * AI only where a top-10 match's job or candidate changed. Catches manual edits and skipped runs.
 * Schedule once (after deploy): System.schedule('Qbay nightly matching', '0 0 2 * * ?', new JobMatchNightly());
 */
public without sharing class JobMatchNightly implements Schedulable {
    @TestVisible private static Boolean simulateFailure = false; // test only: reaches the catch below
    public void execute(SchedulableContext ctx) {
        // Fix 3 (14-12-2026): a failed run is written to Error_Log instead of failing silently
        try {
            if (simulateFailure) throw new IllegalArgumentException('Simulated nightly failure');
            List<Id> ids = new List<Id>(new Map<Id, Opportunity>(JobMatchEngine.queryJobs(null, true)).keySet());
            JobMatchJob.enqueueJobs(ids);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'JobMatchNightly', 'execute');
        }
    }
}