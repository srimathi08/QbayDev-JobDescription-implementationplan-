/**
 * LinkedIn fetch (02-12-2026): Apex behind the linkedinFetch card on the candidate Account page.
 *  - getCard: what the card shows (status, limit, resume vs LinkedIn scores per job)
 *  - setConsent: candidate consent tick
 *  - saveProfile: stores the profile the Chrome extension read, then queues LinkedInScoreJob
 *  - markResult: records Not found / Failed when the extension could not read a profile
 * Candidates are never created here; the resume intake creates them.
 */
public with sharing class LinkedInFetchController {

    public class Row {
        @AuraEnabled public Id matchId;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public Decimal resumeScore;
        @AuraEnabled public Decimal linkedInScore;
        @AuraEnabled public Decimal verifiedScore;
        @AuraEnabled public String verdict;
        @AuraEnabled public String reasons;
    }

    public class Card {
        @AuraEnabled public Boolean enabled;
        @AuraEnabled public Id accountId;
        @AuraEnabled public String name;
        @AuraEnabled public String linkedInUrl;
        @AuraEnabled public String searchUrl;
        @AuraEnabled public String status;
        @AuraEnabled public Datetime capturedOn;
        @AuraEnabled public String capturedBy;
        @AuraEnabled public Boolean consent;
        @AuraEnabled public Integer usedToday;
        @AuraEnabled public Integer dailyLimit;
        @AuraEnabled public Boolean scoringPending;
        @AuraEnabled public List<Row> rows = new List<Row>();
    }

    public class SaveResult {
        @AuraEnabled public Boolean saved = false;
        @AuraEnabled public Boolean needsConfirm = false;
        @AuraEnabled public Boolean unchanged = false;
        @AuraEnabled public Boolean scoring = false; // true only when a LinkedInScoreJob was queued
        @AuraEnabled public String linkedInName;
        @AuraEnabled public String message;
    }

    @TestVisible static Integer limitOverride;
    @TestVisible static Boolean enabledOverride;

    @AuraEnabled
    public static Card getCard(Id accountId) {
        Account a = load(accountId);
        Card c = new Card();
        c.enabled = isEnabled();
        c.accountId = a.Id;
        c.name = a.Name;
        c.linkedInUrl = String.isNotBlank(a.LinkedIn__c) ? a.LinkedIn__c : null;
        c.searchUrl = searchUrl(a);
        c.status = String.isBlank(a.LinkedIn_Status__c) ? 'Not captured' : a.LinkedIn_Status__c;
        c.capturedOn = a.LinkedIn_Captured_On__c;
        c.capturedBy = a.LinkedIn_Captured_By__r?.Name;
        c.consent = a.LinkedIn_Consent__c == true;
        c.usedToday = usedToday();
        c.dailyLimit = dailyLimit();
        c.scoringPending = false;
        for (Job_Match__c m : [
            SELECT Id, Opportunity_Name__c, Opportunity_Name__r.Name, Match_Score__c, LinkedIn_Match_Score__c,
                   Verified_Score__c, Score_Verdict__c, Verdict_Reasons__c, LinkedIn_Scored_On__c
            FROM Job_Match__c
            WHERE Candidate_Name__c = :accountId
            ORDER BY Match_Score__c DESC NULLS LAST
            LIMIT :LinkedInScoreJob.MAX_JOBS
        ]) {
            Row r = new Row();
            r.matchId = m.Id;
            r.jobId = m.Opportunity_Name__c;
            r.jobName = m.Opportunity_Name__r?.Name;
            r.resumeScore = m.Match_Score__c;
            r.linkedInScore = m.LinkedIn_Match_Score__c;
            r.verifiedScore = m.Verified_Score__c;
            r.verdict = m.Score_Verdict__c;
            r.reasons = m.Verdict_Reasons__c;
            c.rows.add(r);
            if (a.LinkedIn_Status__c == 'Captured' && a.LinkedIn_Captured_On__c != null
                    && (m.LinkedIn_Scored_On__c == null || m.LinkedIn_Scored_On__c < a.LinkedIn_Captured_On__c)) {
                c.scoringPending = true;
            }
        }
        return c;
    }

    @AuraEnabled
    public static void setConsent(Id accountId, Boolean value) {
        try {
            update new Account(Id = accountId, LinkedIn_Consent__c = value == true);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'LinkedInFetchController', 'setConsent');
            throw aura('Could not save consent: ' + e.getMessage());
        }
    }

    /**
     * Saves the profile the extension read. When the LinkedIn name does not look like the candidate and
     * confirmed is false, nothing is saved and needsConfirm is returned so the recruiter can check.
     */
    @AuraEnabled
    public static SaveResult saveProfile(Id accountId, String profileJson, Boolean confirmed) {
        SaveResult res = new SaveResult();
        if (!isEnabled()) throw aura('LinkedIn fetch is switched off (LinkedIn Fetch Setting).');
        Account a = load(accountId);
        if (a.LinkedIn_Consent__c != true) throw aura('Tick the candidate consent box first.');
        if (usedToday() >= dailyLimit()) {
            throw aura('Daily LinkedIn fetch limit reached (' + dailyLimit() + '). Try again tomorrow.');
        }

        LinkedInProfileMapper.Profile p;
        try {
            p = LinkedInProfileMapper.parse(profileJson);
        } catch (LinkedInProfileMapper.ProfileException e) {
            // the card calls markResult('Failed') itself: a thrown error rolls back any save here
            throw aura(e.getMessage());
        }
        String url = LinkedInProfileMapper.canonicalUrl(p.profileUrl);
        if (url == null) throw aura('The page was not a LinkedIn profile (linkedin.com/in/...).');
        // Incomplete read (02-12-2026): only a name is not enough to score against a job; keep the old data
        if (p.experience.isEmpty() && p.skills.isEmpty() && p.education.isEmpty()) {
            throw aura('Incomplete read: LinkedIn showed only the name, with no experience, education or skills. '
                + 'Nothing was saved and the scores did not change. Try again; if it repeats, tell the Qbay admin.');
        }

        res.linkedInName = p.name;
        if (confirmed != true && !LinkedInProfileMapper.sameName(a.Name, p.name)) {
            res.needsConfirm = true;
            res.message = 'The LinkedIn profile belongs to "' + p.name + '", not "' + a.Name + '". Save it anyway?';
            return res;
        }

        String hash = LinkedInProfileMapper.hashOf(p);
        res.unchanged = hash == a.LinkedIn_Data_Hash__c && a.LinkedIn_Status__c == 'Captured';

        Datetime now = Datetime.now();
        Account u = new Account(Id = a.Id);
        LinkedInProfileMapper.applyTo(u, p);
        u.LinkedIn_Status__c = 'Captured';
        u.LinkedIn_Captured_On__c = now;
        u.LinkedIn_Captured_By__c = UserInfo.getUserId();
        if (String.isBlank(a.LinkedIn__c)) u.LinkedIn__c = url;
        try {
            update u;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'LinkedInFetchController', 'saveProfile');
            throw aura('Could not save the LinkedIn data: ' + e.getMessage());
        }

        // Fix 03-12-2026: an unchanged profile moved Captured_On forward but queued no scoring, so the card saw
        // "scoring pending" and spun for 80 s. Now: score when the profile changed or any match has no LinkedIn
        // score yet; otherwise mark the existing scores as checked against this capture.
        List<Job_Match__c> scored = new List<Job_Match__c>();
        Boolean anyUnscored = false;
        for (Job_Match__c m : [SELECT Id, LinkedIn_Scored_On__c FROM Job_Match__c WHERE Candidate_Name__c = :a.Id
                               ORDER BY Match_Score__c DESC NULLS LAST LIMIT :LinkedInScoreJob.MAX_JOBS]) {
            if (m.LinkedIn_Scored_On__c == null) anyUnscored = true;
            scored.add(new Job_Match__c(Id = m.Id, LinkedIn_Scored_On__c = now));
        }
        if (!res.unchanged || anyUnscored) {
            if (!scored.isEmpty()) {
                System.enqueueJob(new LinkedInScoreJob(a.Id));
                res.scoring = true;
                res.message = 'Saved. LinkedIn scores are being calculated.';
            } else {
                res.message = 'Saved. The candidate has no job matches yet, so there is nothing to score.';
            }
        } else {
            Database.update(scored, false);
            res.message = 'Saved. The profile has not changed, so the scores stay the same.';
        }
        res.saved = true;
        return res;
    }

    /** status: Not found (no profile at the URL / recruiter cancelled) or Failed (page could not be read). */
    @AuraEnabled
    public static void markResult(Id accountId, String status) {
        if (status != 'Not found' && status != 'Failed') throw aura('Unknown status: ' + status);
        try {
            update new Account(Id = accountId, LinkedIn_Status__c = status);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'LinkedInFetchController', 'markResult');
            throw aura('Could not save the status: ' + e.getMessage());
        }
    }

    // ------------------------------------------------------------------ helpers

    static Account load(Id accountId) {
        List<Account> rows = [
            SELECT Id, Name, LinkedIn__c, Current_Organization__c, LinkedIn_Status__c, LinkedIn_Captured_On__c,
                   LinkedIn_Captured_By__r.Name, LinkedIn_Consent__c, LinkedIn_Data_Hash__c
            FROM Account WHERE Id = :accountId LIMIT 1
        ];
        if (rows.isEmpty()) throw aura('Candidate not found.');
        return rows[0];
    }

    @TestVisible
    static String searchUrl(Account a) {
        // 03-12-2026: name only. LinkedIn returns only people matching every word, so adding the resume employer
        // found nobody when it differs from LinkedIn (Srimathi: resume "Example Technology Solutions", LinkedIn
        // Quadrobay). The recruiter picks the right person from the results anyway.
        String q = a.Name == null ? '' : a.Name.trim();
        return 'https://www.linkedin.com/search/results/people/?keywords=' + EncodingUtil.urlEncode(q, 'UTF-8');
    }

    public static Integer usedToday() {
        Id me = UserInfo.getUserId();
        return [SELECT COUNT() FROM Account WHERE LinkedIn_Captured_By__c = :me AND LinkedIn_Captured_On__c = TODAY];
    }

    static LinkedIn_Fetch_Setting__mdt setting() {
        return LinkedIn_Fetch_Setting__mdt.getInstance('Default');
    }

    public static Boolean isEnabled() {
        if (enabledOverride != null) return enabledOverride;
        LinkedIn_Fetch_Setting__mdt s = setting();
        return s == null || s.Enabled__c == true;
    }

    public static Integer dailyLimit() {
        if (limitOverride != null) return limitOverride;
        LinkedIn_Fetch_Setting__mdt s = setting();
        return (s == null || s.Daily_Limit__c == null) ? 60 : s.Daily_Limit__c.intValue();
    }

    static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}