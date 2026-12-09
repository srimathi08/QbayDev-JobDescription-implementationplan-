/**
 * Runs candidate matching in the background (27-11-2026).
 *
 *  1. Quick fit (JobMatchEngine): jobs in chunks of JOBS_PER_RUN, or a few candidates against the open jobs.
 *  2. AI fit: Einstein prompt Qbay_Job_Fit, AI_PER_RUN matches per run, only for the queue that step 1 builds
 *     (Match Setting: top 5 per job with quick fit >= 30; a new resume only its best 3 jobs with quick fit >= 60).
 *     A match whose job and candidate text did not change since the last AI answer is skipped, so re-runs cost no tokens.
 *  3. Daily AI budget (fix 7, 09-12-2026): at most Match Setting "Daily AI Budget" Einstein calls a day (default 100).
 *     Above it the matches stay "Waiting for AI" and JobMatchCatchUp picks them up the next morning.
 *     Resume and JD reading (extraction) does not go through here, so it is never blocked.
 * Errors are saved on the match (Match_Status__c = Error, Error_Message__c) instead of being lost.
 */
public without sharing class JobMatchJob implements Queueable, Database.AllowsCallouts {

    public static final String TEMPLATE = 'Qbay_Job_Fit';
    static final Integer JOBS_PER_RUN = 5;
    static final Integer AI_PER_RUN = 10;

    @TestVisible static String mockResponse;

    private List<Id> jobIds = new List<Id>();
    private Set<Id> candidateIds = new Set<Id>();
    @TestVisible private List<Id> aiQueue = new List<Id>();

    /** Score these jobs against every candidate. */
    public JobMatchJob(List<Id> jobIds) {
        this.jobIds = jobIds == null ? new List<Id>() : new List<Id>(new Set<Id>(jobIds));
    }

    /** Reverse matching: score these candidates against the open jobs of the last 90 days. */
    public JobMatchJob(Set<Id> candidateIds) {
        this.candidateIds = candidateIds == null ? new Set<Id>() : candidateIds;
    }

    /** AI stage only, for matches that are already "Waiting for AI" (JobMatchCatchUp). */
    public static Id enqueueAi(List<Id> matchIds) {
        if (matchIds == null || matchIds.isEmpty()) return null;
        JobMatchJob j = new JobMatchJob();
        j.aiQueue.addAll(matchIds);
        return enqueue(j);
    }

    private JobMatchJob() {
    }

    // ---------------------------------------------------------------- entry points

    /** Safe to call from triggers and other async jobs: skips (the nightly run catches up) when no queueable slot is left. */
    public static Id enqueueJobs(List<Id> jobIds) {
        if (jobIds == null || jobIds.isEmpty()) return null;
        return enqueue(new JobMatchJob(jobIds));
    }

    public static Id enqueueCandidates(Set<Id> candidateIds) {
        if (candidateIds == null || candidateIds.isEmpty()) return null;
        return enqueue(new JobMatchJob(candidateIds));
    }

    static Id enqueue(JobMatchJob job) {
        try {
            if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) return null;
            return System.enqueueJob(job);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'JobMatchJob', 'enqueue');
            return null;
        }
    }

    // ---------------------------------------------------------------- run

    public void execute(QueueableContext ctx) {
        JobMatchJob next;
        try {
            next = runOnce();
        } catch (Exception e) {
            UtilityClass.createElog(e, 'JobMatchJob', 'execute');
        }
        if (next != null && !Test.isRunningTest()) System.enqueueJob(next);
    }

    /** Does one slice of work and returns the job for the next slice (or null when done). */
    @TestVisible
    JobMatchJob runOnce() {
        JobMatchJob next = new JobMatchJob();
        next.aiQueue.addAll(aiQueue);

        if (!jobIds.isEmpty()) {
            Set<Id> slice = new Set<Id>();
            List<Id> rest = new List<Id>();
            for (Id i : jobIds) {
                if (slice.size() < JOBS_PER_RUN) slice.add(i); else rest.add(i);
            }
            next.aiQueue.addAll(JobMatchEngine.scoreJobs(slice).aiQueue);
            next.jobIds = rest;
        } else if (!candidateIds.isEmpty()) {
            next.aiQueue.addAll(JobMatchEngine.scoreCandidates(candidateIds).aiQueue);
        } else if (!aiQueue.isEmpty()) {
            List<Id> slice = new List<Id>();
            next.aiQueue = new List<Id>();
            for (Id i : aiQueue) {
                if (slice.size() < AI_PER_RUN) slice.add(i); else next.aiQueue.add(i);
            }
            if (budgetLeft() <= 0) {
                // fix 7: today's budget is used up; the matches stay "Waiting for AI" until the morning run
                JobMatchCatchUp.scheduleTomorrow();
                return null;
            }
            aiScore(slice);
        }
        Boolean more = !next.jobIds.isEmpty() || !next.aiQueue.isEmpty();
        return more ? next : null;
    }

    // ---------------------------------------------------------------- AI stage

    /** Einstein job-fit calls still allowed today (Match Setting "Daily AI Budget"; 0 there = no limit). */
    public static Integer budgetLeft() {
        Integer budget = JobMatchEngine.settings().dailyBudget;
        if (budget == null || budget <= 0) return 2147483647;
        return Math.max(0, budget - callsToday());
    }

    public static Integer callsToday() {
        return [SELECT COUNT() FROM Job_Match__c WHERE AI_Called_On__c = TODAY];
    }

    public static Integer aiScore(List<Id> matchIds) {
        Integer left = budgetLeft();
        List<Job_Match__c> rows = [
            SELECT Id, Opportunity_Name__c, Candidate_Name__c, Quick_Fit_Score__c, AI_Fit_Score__c, AI_Input_Hash__c
            FROM Job_Match__c WHERE Id IN :matchIds
        ];
        Set<Id> jobIds = new Set<Id>();
        Set<Id> personIds = new Set<Id>();
        for (Job_Match__c m : rows) {
            jobIds.add(m.Opportunity_Name__c);
            personIds.add(m.Candidate_Name__c);
        }
        Map<Id, String> jobTexts = new Map<Id, String>();
        for (Opportunity o : JobMatchEngine.queryJobs(jobIds, false)) {
            jobTexts.put(o.Id, JobMatchEngine.jobText(JobMatchEngine.jobProfile(o)));
        }
        Map<Id, String> personTexts = new Map<Id, String>();
        for (Account a : JobMatchEngine.queryPeople(personIds)) {
            personTexts.put(a.Id, JobMatchEngine.personText(JobMatchEngine.personProfile(a)));
        }

        // all callouts first, then one update
        List<Job_Match__c> updates = new List<Job_Match__c>();
        Integer calls = 0;
        for (Job_Match__c m : rows) {
            String job = jobTexts.get(m.Opportunity_Name__c);
            String person = personTexts.get(m.Candidate_Name__c);
            if (job == null || person == null) continue;
            String hash = JobMatchEngine.fingerprint(job, person);
            if (hash == m.AI_Input_Hash__c && m.AI_Fit_Score__c != null) continue; // nothing changed: no tokens spent
            if (calls >= left) {
                // fix 7: over today's budget - leave it "Waiting for AI" for tomorrow
                JobMatchCatchUp.scheduleTomorrow();
                break;
            }
            Job_Match__c u = new Job_Match__c(Id = m.Id, Scored_On__c = Datetime.now(), AI_Called_On__c = Datetime.now());
            try {
                calls++;
                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(cleanJson(callPrompt(job, person)));
                Integer score = Math.max(0, Math.min(100, Integer.valueOf(String.valueOf(parsed.get('score')).replaceAll('[^0-9]', ''))));
                String strengths = parsed.get('strengths') == null ? '' : String.valueOf(parsed.get('strengths'));
                String gaps = parsed.get('gaps') == null ? '' : String.valueOf(parsed.get('gaps'));
                u.AI_Fit_Score__c = score;
                u.Match_Score__c = JobMatchEngine.blend(m.Quick_Fit_Score__c, score);
                u.AI_Input_Hash__c = hash;
                u.Match_Status__c = 'AI Scored';
                u.Error_Message__c = null;
                u.Explanation__c = 'Score ' + u.Match_Score__c + '/100 = average of quick fit ' + m.Quick_Fit_Score__c + ' and AI fit ' + score + '. '
                    + (String.isNotBlank(strengths) ? 'Strengths: ' + strengths.trim() + ' ' : '')
                    + (String.isNotBlank(gaps) ? 'Gaps: ' + gaps.trim() : '');
            } catch (Exception e) {
                u.Match_Status__c = 'Error';
                u.Error_Message__c = ('AI scoring failed: ' + e.getMessage()).left(255);
            }
            updates.add(u);
        }
        if (!updates.isEmpty()) Database.update(updates, false);
        return calls;
    }

    @TestVisible
    static String callPrompt(String job, String person) {
        // P12 (07-12-2026, switch retired 08-12-2026): the AI call goes through the shared AiService
        AiService.Request r = new AiService.Request(TEMPLATE).input('Input:job', job).input('Input:candidate', person);
        r.emptyMessage = 'The AI returned an empty answer.';
        r.mock = mockResponse;
        r.source = 'JobMatchJob';
        return AiService.call(r);
    }

    @TestVisible
    static String cleanJson(String s) {
        return AiService.cleanJson(s);
    }
}