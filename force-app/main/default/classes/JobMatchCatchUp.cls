/**
 * Fix 7 (09-12-2026): picks up the matches left "Waiting for AI" when the daily AI budget
 * (Match Setting "Daily AI Budget") ran out. Scheduled once, for 7:00 the next morning, by JobMatchJob,
 * and only when the budget was hit. It runs one time; the next one is scheduled again only if needed.
 */
public without sharing class JobMatchCatchUp implements Schedulable {

    public static final String JOB_NAME = 'Match AI catch-up (budget)';
    static final Integer MAX_ROWS = 2000;

    public void execute(SchedulableContext ctx) {
        try {
            List<Id> ids = new List<Id>();
            for (Job_Match__c m : [
                SELECT Id FROM Job_Match__c
                WHERE Match_Status__c = 'Waiting for AI' AND Match_Key__c != null
                ORDER BY Quick_Fit_Score__c DESC NULLS LAST, CreatedDate
                LIMIT :MAX_ROWS
            ]) ids.add(m.Id);
            JobMatchJob.enqueueAi(ids);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'JobMatchCatchUp', 'execute');
        }
    }

    /** Schedules the catch-up for tomorrow 7:00 (user time zone of the running user) unless one is already waiting. */
    public static void scheduleTomorrow() {
        try {
            if (![SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME AND State IN ('WAITING', 'ACQUIRED', 'EXECUTING') LIMIT 1].isEmpty()) return;
            // a finished one-off keeps its name; remove it so the name can be used again
            for (CronTrigger old : [SELECT Id FROM CronTrigger WHERE CronJobDetail.Name = :JOB_NAME LIMIT 5]) System.abortJob(old.Id);
            Date d = Date.today().addDays(1);
            String cron = '0 0 7 ' + d.day() + ' ' + d.month() + ' ? ' + d.year();
            System.schedule(JOB_NAME, cron, new JobMatchCatchUp());
        } catch (Exception e) {
            UtilityClass.createElog(e, 'JobMatchCatchUp', 'scheduleTomorrow');
        }
    }
}
