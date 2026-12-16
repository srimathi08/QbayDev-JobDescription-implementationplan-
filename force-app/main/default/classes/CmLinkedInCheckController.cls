/**
 * CM-LI (07-12-2026): LinkedIn check inside the Candidate Matching tab.
 *
 * getRows    - every Candidate account (record type Candidates), not only 50+ Job_Match rows, with the best match on an
 *              open Resourcing job, the top 3 open jobs at 50+ and a group: notfetched / todo / the LinkedIn verdict.
 * scoreNow   - bulk LinkedIn score on an explicit click: at most MAX_PER_CLICK candidates that already have LinkedIn data
 *              and at least one job match. Runs the existing LinkedInScoreJob logic one candidate after another in a
 *              chained Queueable (no parallel prompt calls). Nothing is scored automatically.
 */
public with sharing class CmLinkedInCheckController {

    public static final Integer MAX_PER_CLICK = 50;
    public static final Decimal MIN_FIT = 50;
    static final Integer CANDIDATE_LIMIT = 2000;

    public class JobFit {
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public Decimal score;
    }

    public class Row {
        @AuraEnabled public Id candidateId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public String designation;
        @AuraEnabled public String location;
        @AuraEnabled public String skills;
        @AuraEnabled public String linkedInUrl;
        @AuraEnabled public Boolean fetched = false;
        @AuraEnabled public Datetime capturedOn;
        @AuraEnabled public Boolean scored = false;
        @AuraEnabled public Integer matchCount = 0;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public String client;
        @AuraEnabled public Decimal resumeScore;
        @AuraEnabled public Decimal linkedInScore;
        @AuraEnabled public Decimal finalScore;
        @AuraEnabled public String verdict;
        @AuraEnabled public String grp;
        @AuraEnabled public Boolean canScore = false;
        @AuraEnabled public List<JobFit> fits = new List<JobFit>();
    }

    @AuraEnabled
    public static List<Row> getRows() {
        try {
            Map<Id, Row> rows = new Map<Id, Row>();
            for (Account a : [
                SELECT Id, Name, Designation__c, Current_Location__c, LinkedIn__c, LinkedIn_Status__c, LinkedIn_Captured_On__c,
                       LinkedIn_Skills__c
                FROM Account
                WHERE RecordType.DeveloperName = 'Candidates'
                ORDER BY CreatedDate DESC
                LIMIT :CANDIDATE_LIMIT
            ]) {
                Row r = new Row();
                r.candidateId = a.Id;
                r.candidateName = a.Name;
                r.designation = a.Designation__c;
                r.location = a.Current_Location__c;
                r.skills = a.LinkedIn_Skills__c == null ? null : a.LinkedIn_Skills__c.left(300);
                r.linkedInUrl = a.LinkedIn__c;
                r.fetched = String.valueOf(a.LinkedIn_Status__c) == 'Captured';
                r.capturedOn = a.LinkedIn_Captured_On__c;
                rows.put(a.Id, r);
            }
            if (!rows.isEmpty()) {
                for (Job_Match__c m : [
                    SELECT Candidate_Name__c, Opportunity_Name__c, Opportunity_Name__r.Name, Opportunity_Name__r.Account.Name,
                           Opportunity_Name__r.IsClosed, Opportunity_Name__r.RecordType.DeveloperName,
                           Match_Score__c, Final_Score__c, LinkedIn_Match_Score__c, Score_Verdict__c
                    FROM Job_Match__c
                    WHERE Candidate_Name__c IN :rows.keySet()
                    ORDER BY Final_Score__c DESC NULLS LAST, Match_Score__c DESC NULLS LAST
                    LIMIT 10000
                ]) {
                    Row r = rows.get(m.Candidate_Name__c);
                    r.matchCount++;
                    if (m.LinkedIn_Match_Score__c != null) r.scored = true;
                    Boolean open = m.Opportunity_Name__r != null && m.Opportunity_Name__r.IsClosed == false
                        && m.Opportunity_Name__r.RecordType?.DeveloperName == 'Resourcing';
                    if (!open) continue;
                    Decimal s = m.Final_Score__c != null ? m.Final_Score__c : m.Match_Score__c;
                    if (r.jobId == null) {
                        r.jobId = m.Opportunity_Name__c;
                        r.jobName = m.Opportunity_Name__r.Name;
                        r.client = m.Opportunity_Name__r.Account?.Name;
                        r.resumeScore = m.Match_Score__c;
                        r.linkedInScore = m.LinkedIn_Match_Score__c;
                        r.finalScore = s;
                        r.verdict = m.Score_Verdict__c;
                    }
                    if (s != null && s >= MIN_FIT && r.fits.size() < 3) {
                        JobFit f = new JobFit();
                        f.jobId = m.Opportunity_Name__c;
                        f.jobName = m.Opportunity_Name__r.Name;
                        f.score = s;
                        r.fits.add(f);
                    }
                }
            }
            for (Row r : rows.values()) {
                if (!r.fetched) r.grp = 'notfetched';
                else if (r.verdict != null && r.verdict != 'Unverified' && r.linkedInScore != null) r.grp = r.verdict;
                else r.grp = 'todo';
                r.canScore = r.fetched && r.matchCount > 0;
            }
            return rows.values();
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CmLinkedInCheckController', 'getRows');
            throw aura(CmErrors.friendly('Could not load the LinkedIn check', e));
        }
    }

    /** Queues the LinkedIn score for the given candidates (explicit click only). Returns how many were queued. */
    @AuraEnabled
    public static Integer scoreNow(List<Id> candidateIds) {
        if (candidateIds == null || candidateIds.isEmpty()) throw aura('Select at least one candidate.');
        if (candidateIds.size() > MAX_PER_CLICK) throw aura('At most ' + MAX_PER_CLICK + ' candidates per click.');
        Set<Id> withMatches = new Set<Id>();
        for (AggregateResult ar : [SELECT Candidate_Name__c c FROM Job_Match__c WHERE Candidate_Name__c IN :candidateIds GROUP BY Candidate_Name__c]) {
            withMatches.add((Id) ar.get('c'));
        }
        List<Id> ready = new List<Id>();
        for (Account a : [SELECT Id, LinkedIn_Status__c FROM Account WHERE Id IN :candidateIds AND RecordType.DeveloperName = 'Candidates']) {
            if (String.valueOf(a.LinkedIn_Status__c) == 'Captured' && withMatches.contains(a.Id)) ready.add(a.Id);
        }
        if (ready.isEmpty()) throw aura('None of the selected candidates has LinkedIn data and a job match to score.');
        System.enqueueJob(new CmLinkedInBulkScoreJob(ready));
        return ready.size();
    }

    static AuraHandledException aura(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}