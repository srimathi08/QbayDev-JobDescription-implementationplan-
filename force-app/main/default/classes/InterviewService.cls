/**
 * Interview booking rules (30-11-2026), run before an Interview__c is saved.
 *
 *  - New interview without a stage gets "Interview Scheduled".
 *  - Time changed: the first booked time is kept (Original_Date_Time__c), Reschedule_Count__c goes up by one,
 *    and an open, requested or no-show interview becomes "Rescheduled".
 *  - Blocks a second open interview for the same candidate, job and round.
 *  - Blocks double booking: the candidate or the interviewer already has another open interview within an hour.
 *  - Blocks booking a blacklisted candidate.
 * Field rules that need no other records (future time, reasons, rating) are validation rules on Interview__c.
 */
public without sharing class InterviewService {

    public static final String STAGE_SCHEDULED = 'Interview Scheduled';
    public static final String STAGE_RESCHEDULED = 'Rescheduled';
    /** Stages of an interview that is still going to happen. */
    public static final Set<String> OPEN_STAGES = new Set<String>{ STAGE_SCHEDULED, 'Confirmed', STAGE_RESCHEDULED, 'Reschedule Requested' };
    /** Open stages that hold a time slot (a requested reschedule waits for a new time). */
    static final Set<String> BOOKED_STAGES = new Set<String>{ STAGE_SCHEDULED, 'Confirmed', STAGE_RESCHEDULED };
    static final Set<String> BECOMES_RESCHEDULED = new Set<String>{ STAGE_SCHEDULED, 'Confirmed', 'Reschedule Requested', 'No Show' };
    static final Long ONE_HOUR_MS = 60L * 60L * 1000L;

    public static void beforeSave(List<Interview__c> records, Map<Id, Interview__c> oldMap) {
        setDefaultsAndHistory(records, oldMap);
        checkBookings(records, oldMap);
    }

    static void setDefaultsAndHistory(List<Interview__c> records, Map<Id, Interview__c> oldMap) {
        for (Interview__c i : records) {
            Interview__c old = oldMap == null ? null : oldMap.get(i.Id);
            if (old == null) {
                if (String.isBlank(i.Interview_Stage__c)) i.Interview_Stage__c = STAGE_SCHEDULED;
                if (i.Reschedule_Count__c == null) i.Reschedule_Count__c = 0;
                continue;
            }
            Boolean moved = old.Scheduled_Date_Time__c != null && i.Scheduled_Date_Time__c != null
                && i.Scheduled_Date_Time__c != old.Scheduled_Date_Time__c;
            if (!moved) continue;
            if (i.Original_Date_Time__c == null) i.Original_Date_Time__c = old.Scheduled_Date_Time__c;
            i.Reschedule_Count__c = (old.Reschedule_Count__c == null ? 0 : old.Reschedule_Count__c) + 1;
            if (BECOMES_RESCHEDULED.contains(i.Interview_Stage__c)) i.Interview_Stage__c = STAGE_RESCHEDULED;
        }
    }

    static void checkBookings(List<Interview__c> records, Map<Id, Interview__c> oldMap) {
        List<Interview__c> toCheck = new List<Interview__c>();
        Set<Id> people = new Set<Id>();
        Set<Id> candidates = new Set<Id>();
        Set<Id> jobs = new Set<Id>();
        Datetime earliest;
        Datetime latest;
        for (Interview__c i : records) {
            if (!OPEN_STAGES.contains(i.Interview_Stage__c)) continue;
            Interview__c old = oldMap == null ? null : oldMap.get(i.Id);
            Boolean relevant = old == null
                || i.Scheduled_Date_Time__c != old.Scheduled_Date_Time__c
                || i.Candidate_Name__c != old.Candidate_Name__c
                || i.Interviewer_Name__c != old.Interviewer_Name__c
                || i.Opportunity__c != old.Opportunity__c
                || i.Interview_Round__c != old.Interview_Round__c
                || !OPEN_STAGES.contains(old.Interview_Stage__c);
            if (!relevant) continue;
            toCheck.add(i);
            if (i.Candidate_Name__c != null) { people.add(i.Candidate_Name__c); candidates.add(i.Candidate_Name__c); }
            if (i.Interviewer_Name__c != null) people.add(i.Interviewer_Name__c);
            if (i.Opportunity__c != null) jobs.add(i.Opportunity__c);
            if (i.Scheduled_Date_Time__c != null) {
                if (earliest == null || i.Scheduled_Date_Time__c < earliest) earliest = i.Scheduled_Date_Time__c;
                if (latest == null || i.Scheduled_Date_Time__c > latest) latest = i.Scheduled_Date_Time__c;
            }
        }
        if (toCheck.isEmpty()) return;

        // blacklisted candidates
        Set<Id> blacklisted = new Map<Id, Account>([
            SELECT Id FROM Account WHERE Id IN :candidates AND Status__c = 'Blacklist'
        ]).keySet();

        // other open interviews that could clash (saved ones, plus the others in this save)
        Set<Id> selfIds = new Set<Id>();
        for (Interview__c i : toCheck) if (i.Id != null) selfIds.add(i.Id);
        List<Interview__c> others = new List<Interview__c>();
        Set<String> openStages = OPEN_STAGES;
        if (!candidates.isEmpty() && !jobs.isEmpty()) {
            others.addAll([
                SELECT Id, Candidate_Name__c, Interviewer_Name__c, Opportunity__c, Interview_Round__c,
                       Interview_Stage__c, Scheduled_Date_Time__c
                FROM Interview__c
                WHERE Candidate_Name__c IN :candidates AND Opportunity__c IN :jobs
                  AND Interview_Stage__c IN :openStages AND Id NOT IN :selfIds
                LIMIT 2000
            ]);
        }
        if (earliest != null && !people.isEmpty()) {
            Datetime fromTime = earliest.addHours(-1);
            Datetime toTime = latest.addHours(1);
            Set<Id> already = new Map<Id, Interview__c>(others).keySet().clone();
            for (Interview__c o : [
                SELECT Id, Candidate_Name__c, Interviewer_Name__c, Opportunity__c, Interview_Round__c,
                       Interview_Stage__c, Scheduled_Date_Time__c
                FROM Interview__c
                WHERE (Candidate_Name__c IN :people OR Interviewer_Name__c IN :people)
                  AND Interview_Stage__c IN :openStages AND Id NOT IN :selfIds
                  AND Scheduled_Date_Time__c > :fromTime AND Scheduled_Date_Time__c < :toTime
                LIMIT 2000
            ]) {
                if (!already.contains(o.Id)) others.add(o);
            }
        }

        for (Integer k = 0; k < toCheck.size(); k++) {
            Interview__c i = toCheck[k];
            if (blacklisted.contains(i.Candidate_Name__c)) {
                i.addError('This candidate is blacklisted, so an interview cannot be booked.');
                continue;
            }
            List<Interview__c> pool = new List<Interview__c>(others);
            for (Integer m = 0; m < toCheck.size(); m++) if (m != k) pool.add(toCheck[m]);
            String problem = clash(i, pool);
            if (problem != null) i.addError(problem);
        }
    }

    /** The first rule this interview breaks against the other open interviews, or null. */
    @TestVisible
    static String clash(Interview__c i, List<Interview__c> others) {
        for (Interview__c o : others) {
            if (i.Id != null && o.Id == i.Id) continue;
            if (o.Candidate_Name__c == i.Candidate_Name__c && o.Opportunity__c == i.Opportunity__c
                    && o.Interview_Round__c == i.Interview_Round__c && i.Candidate_Name__c != null) {
                return 'This candidate already has an open ' + roundText(o) + ' interview for this job'
                    + when(o) + '. Reschedule or close that interview instead of booking a new one.';
            }
        }
        if (i.Scheduled_Date_Time__c == null || !BOOKED_STAGES.contains(i.Interview_Stage__c)) return null;
        for (Interview__c o : others) {
            if (o.Scheduled_Date_Time__c == null || !BOOKED_STAGES.contains(o.Interview_Stage__c)) continue;
            if (Math.abs(o.Scheduled_Date_Time__c.getTime() - i.Scheduled_Date_Time__c.getTime()) >= ONE_HOUR_MS) continue;
            if (i.Candidate_Name__c != null && (o.Candidate_Name__c == i.Candidate_Name__c || o.Interviewer_Name__c == i.Candidate_Name__c)) {
                return 'The candidate already has another interview' + when(o) + '. Choose a time at least one hour apart.';
            }
            if (i.Interviewer_Name__c != null && (o.Interviewer_Name__c == i.Interviewer_Name__c || o.Candidate_Name__c == i.Interviewer_Name__c)) {
                return 'The interviewer already has another interview' + when(o) + '. Choose another time or interviewer.';
            }
        }
        return null;
    }

    static String roundText(Interview__c o) {
        return String.isBlank(o.Interview_Round__c) ? 'unnamed round' : o.Interview_Round__c;
    }

    static String when(Interview__c o) {
        return o.Scheduled_Date_Time__c == null ? '' : ' on ' + o.Scheduled_Date_Time__c.format('dd MMM yyyy, h:mm a');
    }
}
