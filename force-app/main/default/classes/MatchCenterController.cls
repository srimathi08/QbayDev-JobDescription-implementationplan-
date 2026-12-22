/**
 * Match Center (03-12-2026): Apex behind the qbayMatchCenter component.
 * One component, four places, chosen from the record it sits on:
 *   tab       - no record: all open jobs (optionally one job)
 *   job       - Opportunity (Resourcing): the tab view fixed to that job
 *   candidate - candidate Account (Candidates / Employee / Contractor): Candidate 360
 *   client    - any other Account: Client 360
 * Every area is a tile (getView); a tile's rows load only when it is opened (getMatches, getJobs, ...).
 * Scores are only read here: JobMatchJob / LinkedInScoreJob / the extension still do the scoring.
 */
public with sharing class MatchCenterController {

    public static final Decimal MIN_STRONG = 70;
    public static final Decimal MIN_SHORTLIST = 50;
    /** about ₹0.88 per prompt call: 2 Flex Credits x US$0.005 x ₹88 */
    public static final Decimal INR_PER_AI_CALL = 0.88;
    public static final String NIGHTLY_JOB = 'Qbay nightly matching';
    static final Set<String> REVIEW_VERDICTS = new Set<String>{ 'Mismatch', 'Resume overstated' };
    static final Set<String> AFTER_PRESENTED = new Set<String>{ 'Presented', 'Client Interview Scheduled', 'Client Interview Completed', 'Selected', 'Joined' };
    static final Set<String> AFTER_CLIENT_INTERVIEW = new Set<String>{ 'Client Interview Scheduled', 'Client Interview Completed', 'Selected', 'Joined' };
    static final Integer ROW_LIMIT = 200;

    // ------------------------------------------------------------------ shapes

    public class Tile {
        @AuraEnabled public String key;
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        @AuraEnabled public String sub;
        @AuraEnabled public Integer badge;
        @AuraEnabled public String tone;      // '', 'good', 'warn', 'bad'
        @AuraEnabled public Integer progress; // 0-100 for checklist tiles, null otherwise
        Tile(String key, String label, String value, String sub) {
            this.key = key; this.label = label; this.value = value; this.sub = sub;
        }
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        Option(String label, String value) { this.label = label; this.value = value; }
    }

    public class View {
        @AuraEnabled public String mode;
        @AuraEnabled public Id contextId;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String title;
        @AuraEnabled public String subtitle;
        @AuraEnabled public String initials;
        @AuraEnabled public String status;
        @AuraEnabled public String phone;
        @AuraEnabled public String email;
        @AuraEnabled public List<Tile> tiles = new List<Tile>();
        @AuraEnabled public List<Option> jobOptions = new List<Option>();
        @AuraEnabled public String defaultTile;
    }

    public class MatchRow {
        @AuraEnabled public Id id;
        @AuraEnabled public Id candidateId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public String designation;
        @AuraEnabled public String experience;
        @AuraEnabled public String location;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public Decimal resumeScore;
        @AuraEnabled public Decimal linkedInScore;
        @AuraEnabled public Decimal finalScore;
        @AuraEnabled public String verdict;
        @AuraEnabled public String reasons;
        @AuraEnabled public String explanation;
        @AuraEnabled public String matched;
        @AuraEnabled public String missing;
        @AuraEnabled public String status;
        @AuraEnabled public String stage;
        @AuraEnabled public Boolean reviewed;
        @AuraEnabled public Integer stepsDone;
        @AuraEnabled public Integer stepsTotal;
        // 22-12-2026 (QA SM-L-001..012): where the person stands, so the ranking does not offer someone who is taken
        @AuraEnabled public String unavailable;      // Blacklisted / Inactive / Not available (null = in the pool)
        @AuraEnabled public Boolean takenElsewhere;  // Selected or Joined on another job
        @AuraEnabled public String interviewHere;    // open interview for this job, e.g. "Interview booked · 22 Dec"
        @AuraEnabled public List<String> notes;      // other jobs: "Joined · Data Analyst (Nimbus QA Labs)"
        @AuraEnabled public String duplicateOf;      // "Same phone as Vikram Sethu"
        @AuraEnabled public Boolean aiChecked;       // AI fit is part of the score
        @AuraEnabled public Decimal quickFit;
    }

    public class JobRow {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String client;
        @AuraEnabled public Date created;
        @AuraEnabled public Integer matched = 0;
        @AuraEnabled public Integer strong = 0;
        @AuraEnabled public Integer presented = 0;
        @AuraEnabled public Decimal best;
        @AuraEnabled public String bestVerdict;
        @AuraEnabled public Integer stepsDone = 0;
        @AuraEnabled public Integer stepsTotal = 0;
        @AuraEnabled public String nextStep;
    }

    public class Step {
        @AuraEnabled public String key;
        @AuraEnabled public String label;
        @AuraEnabled public String action;
        @AuraEnabled public Boolean done = false;
        @AuraEnabled public Boolean auto = false;
        @AuraEnabled public String doneBy;
        @AuraEnabled public Datetime doneOn;
        @AuraEnabled public Date due;
        @AuraEnabled public Boolean overdue = false;
        @AuraEnabled public Boolean dueToday = false;
        @AuraEnabled public String note;
        @AuraEnabled public Id candidateId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public Id matchId;
        @AuraEnabled public Id presentedId;
    }

    public class Post {
        @AuraEnabled public Id id;
        @AuraEnabled public Id parentId;
        @AuraEnabled public String parentName;
        @AuraEnabled public String author;
        @AuraEnabled public Datetime createdOn;
        @AuraEnabled public String body;
        @AuraEnabled public Integer comments;
        @AuraEnabled public Integer likes;
    }

    public class Item {
        @AuraEnabled public Id id;
        @AuraEnabled public String kind;     // Interview, Presented, File, Call, Email, WhatsApp, Task, Event
        @AuraEnabled public String title;
        @AuraEnabled public String detail;
        @AuraEnabled public String status;
        @AuraEnabled public Datetime whenOn;
        @AuraEnabled public Id candidateId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
    }

    public class Automation {
        @AuraEnabled public String nightly;
        @AuraEnabled public Datetime nextRun;
        @AuraEnabled public Integer aiCallsToday = 0;
        @AuraEnabled public Integer linkedInScoredToday = 0;
        @AuraEnabled public Decimal costToday = 0;
        @AuraEnabled public Integer waiting = 0;
        @AuraEnabled public Integer errors = 0;
        @AuraEnabled public Integer fetchesToday = 0;
        @AuraEnabled public Integer fetchLimit = 0;
        @AuraEnabled public Boolean running = false;
        @AuraEnabled public List<MatchRow> errorRows = new List<MatchRow>();
    }

    // ------------------------------------------------------------------ view (tiles)

    @AuraEnabled
    public static View getView(Id contextId, Id jobId) {
        try {
            View v = new View();
            v.mode = modeOf(contextId);
            v.contextId = contextId;
            if (v.mode == 'job') jobId = contextId;
            v.jobId = jobId;
            if (v.mode == 'candidate') candidateView(v);
            else if (v.mode == 'client') clientView(v);
            else workView(v);
            return v;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'getView');
            throw aura(CmErrors.friendly('Match Center could not load', e));
        }
    }

    @TestVisible
    static String modeOf(Id contextId) {
        if (contextId == null) return 'tab';
        String type = contextId.getSobjectType().getDescribe().getName();
        if (type == 'Opportunity') return 'job';
        if (type == 'Account') {
            List<Account> a = [SELECT RecordType.DeveloperName FROM Account WHERE Id = :contextId LIMIT 1];
            if (a.isEmpty()) throw aura('Record not found.');
            return JobMatchEngine.POOL_TYPES.contains(a[0].RecordType.DeveloperName) ? 'candidate' : 'client';
        }
        throw aura('Match Center works on the Match Center tab, jobs and accounts.');
    }

    // tab and job modes: the recruiter's work across open jobs (or one job)
    static void workView(View v) {
        List<Opportunity> jobs = openJobs(null);
        for (Opportunity o : jobs) v.jobOptions.add(new Option(o.Name, o.Id));
        Set<Id> jobIds = new Set<Id>();
        if (v.jobId != null) jobIds.add(v.jobId); else for (Opportunity o : jobs) jobIds.add(o.Id);

        if (v.mode == 'job') {
            Opportunity o = [SELECT Name, Account.Name, StageName FROM Opportunity WHERE Id = :v.jobId];
            v.title = o.Name;
            v.subtitle = (o.Account?.Name == null ? '' : o.Account.Name + ' · ') + o.StageName;
            v.initials = initials(o.Name);
        } else {
            v.title = 'Match Center';
            v.subtitle = v.jobId == null ? 'All open jobs' : nameOf(jobs, v.jobId);
        }

        List<Job_Match__c> ms = matchesFor(jobIds, null);
        Integer strong = 0, shortlist = 0, verified = 0, review = 0;
        Set<Id> withStrong = new Set<Id>();
        for (Job_Match__c m : ms) {
            Decimal f = m.Final_Score__c;
            if (f != null && f >= MIN_STRONG) { strong++; withStrong.add(m.Opportunity_Name__c); }
            if (m.Match_Score__c != null && m.Match_Score__c >= MIN_SHORTLIST) {
                shortlist++;
                if (m.LinkedIn_Match_Score__c != null) verified++;
            }
            if (REVIEW_VERDICTS.contains(m.Score_Verdict__c) && m.Reviewed_On__c == null) review++;
        }
        Integer noStrong = 0;
        for (Id j : jobIds) if (!withStrong.contains(j)) noStrong++;

        Tile t;
        if (v.mode == 'tab') {
            t = new Tile('jobs', 'Open jobs', String.valueOf(jobs.size()), noStrong + ' without a 70+');
            if (noStrong > 0) t.tone = 'warn';
            v.tiles.add(t);
        }
        v.tiles.add(new Tile('best', 'Best-fit candidates', String.valueOf(ms.size()), strong + ' strong 70+'));
        t = new Tile('linkedin', 'LinkedIn verified', verified + ' / ' + shortlist, 'of 50+ candidates');
        if (shortlist > verified) t.badge = shortlist - verified;
        v.tiles.add(t);
        t = new Tile('review', 'Needs review', String.valueOf(review), 'Mismatch or overstated');
        if (review > 0) { t.badge = review; t.tone = 'warn'; }
        v.tiles.add(t);

        if (v.mode == 'job') {
            List<Step> steps = jobSteps(new List<Id>{ v.jobId }).get(v.jobId);
            v.tiles.add(checklistTile('checklist', 'Job checklist', steps));
        } else {
            List<Step> due = dueSteps(ms);
            Integer overdue = 0;
            for (Step s : due) if (s.overdue) overdue++;
            t = new Tile('checklist', 'Checklist due', String.valueOf(due.size()), overdue + ' overdue');
            if (overdue > 0) { t.badge = overdue; t.tone = 'warn'; }
            v.tiles.add(t);
        }

        Set<Id> feedParents = new Set<Id>(jobIds);
        if (v.mode == 'tab') for (Job_Match__c m : ms) feedParents.add(m.Candidate_Name__c);
        v.tiles.add(chatterTile(feedParents));

        Integer upcoming = [SELECT COUNT() FROM Interview__c WHERE Opportunity__c IN :jobIds
                            AND Scheduled_Date_Time__c >= :Datetime.now() AND Scheduled_Date_Time__c <= :Datetime.now().addDays(7)];
        v.tiles.add(new Tile('interviews', 'Interviews', String.valueOf(upcoming), 'next 7 days'));

        Automation a = automation();
        t = new Tile('auto', 'Automations', a.nightly, a.aiCallsToday + ' AI calls · ≈₹' + a.costToday.setScale(0));
        if (a.nightly != 'On') t.tone = 'warn';
        if (a.errors > 0) { t.badge = a.errors; t.tone = 'bad'; }
        v.tiles.add(t);
        v.defaultTile = 'best';
    }

    static void candidateView(View v) {
        Account a = [SELECT Id, Name, Designation__c, Years_of_Experience__c, Current_Location__c, Phone, Personal_Email__c,
                            Employee_Email__c, Status__c, LinkedIn_Status__c, LinkedIn_Headline__c, LinkedIn_Captured_On__c
                     FROM Account WHERE Id = :v.contextId];
        v.title = a.Name;
        v.initials = initials(a.Name);
        v.subtitle = joinNonBlank(new List<String>{ a.Designation__c, a.Years_of_Experience__c, a.Current_Location__c }, ' · ');
        if (String.isNotBlank(a.LinkedIn_Headline__c)) v.subtitle += ' | LinkedIn: ' + a.LinkedIn_Headline__c;
        v.phone = a.Phone;
        v.email = String.isNotBlank(a.Personal_Email__c) ? a.Personal_Email__c : a.Employee_Email__c;

        List<Job_Match__c> ms = matchesFor(null, new Set<Id>{ a.Id });
        for (Job_Match__c m : ms) v.jobOptions.add(new Option(m.Opportunity_Name__r.Name, m.Opportunity_Name__c));
        if (v.jobId == null && !ms.isEmpty()) v.jobId = ms[0].Opportunity_Name__c;

        Decimal best = ms.isEmpty() ? null : ms[0].Final_Score__c;
        Tile t = new Tile('jobs', 'Jobs matched', String.valueOf(ms.size()), best == null ? 'no match yet' : 'best Final ' + best.setScale(0));
        if (best != null && best >= MIN_STRONG) t.tone = 'good';
        v.tiles.add(t);

        String verdict;
        for (Job_Match__c m : ms) if (m.Score_Verdict__c != null && m.Score_Verdict__c != 'Unverified') { verdict = m.Score_Verdict__c; break; }
        String li = verdict != null ? verdict : (a.LinkedIn_Status__c == null ? 'Not checked' : a.LinkedIn_Status__c);
        t = new Tile('linkedin', 'LinkedIn check', li,
            a.LinkedIn_Captured_On__c == null ? 'fetch from LinkedIn' : 'captured ' + a.LinkedIn_Captured_On__c.format('dd-MM'));
        t.tone = verdict == 'Consistent' || verdict == 'LinkedIn stronger' ? 'good' : (REVIEW_VERDICTS.contains(verdict) ? 'bad' : '');
        if (REVIEW_VERDICTS.contains(verdict)) t.badge = 1;
        v.tiles.add(t);

        List<Presented_Candidate__c> pcs = [SELECT Status__c, Opportunity__r.Name FROM Presented_Candidate__c
                                            WHERE Candidate_Name__c = :a.Id ORDER BY LastModifiedDate DESC LIMIT 1];
        String stage = pcs.isEmpty() ? (ms.isEmpty() ? 'New' : 'Matched') : pcs[0].Status__c;
        v.status = stage;
        v.tiles.add(new Tile('pipeline', 'Pipeline', stage, pcs.isEmpty() ? 'not presented' : pcs[0].Opportunity__r?.Name));

        List<Step> steps = v.jobId == null ? new List<Step>() : candidateSteps(a.Id, v.jobId);
        v.tiles.add(checklistTile('checklist', 'Checklist', steps));

        v.tiles.add(chatterTile(new Set<Id>{ a.Id }));

        Integer upcoming = [SELECT COUNT() FROM Interview__c WHERE Candidate_Name__c = :a.Id AND Scheduled_Date_Time__c >= :Datetime.now()];
        Integer allCount = [SELECT COUNT() FROM Interview__c WHERE Candidate_Name__c = :a.Id];
        v.tiles.add(new Tile('interviews', 'Interviews', String.valueOf(allCount), upcoming + ' upcoming'));

        Integer files = [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :a.Id];
        v.tiles.add(new Tile('documents', 'Documents', String.valueOf(files), files == 0 ? 'no files' : 'resume and files'));

        List<Item> acts = activities(a.Id, 1);
        Integer actCount = [SELECT COUNT() FROM Task WHERE WhatId = :a.Id] + communicationCount(a.Id);
        v.tiles.add(new Tile('activity', 'Activity', String.valueOf(actCount),
            acts.isEmpty() ? 'nothing logged' : 'last: ' + acts[0].kind.toLowerCase() + ' ' + acts[0].whenOn.format('dd-MM')));

        for (Step s : steps) {
            if (!s.done) { v.defaultTile = 'checklist'; break; }
        }
        if (v.defaultTile == null) v.defaultTile = 'jobs';
    }

    static void clientView(View v) {
        Account a = [SELECT Id, Name, RecordType.Name, BillingCity, Owner.Name, Phone FROM Account WHERE Id = :v.contextId];
        v.title = a.Name;
        v.initials = initials(a.Name);
        v.subtitle = joinNonBlank(new List<String>{ a.RecordType?.Name, a.BillingCity, 'owner ' + a.Owner.Name }, ' · ');
        v.phone = a.Phone;

        List<Opportunity> jobs = openJobs(a.Id);
        Set<Id> jobIds = new Set<Id>();
        for (Opportunity o : jobs) { jobIds.add(o.Id); v.jobOptions.add(new Option(o.Name, o.Id)); }
        List<Job_Match__c> ms = matchesFor(jobIds, null);

        Set<Id> people = new Set<Id>(), withStrong = new Set<Id>();
        Integer strong = 0, strongVerified = 0;
        for (Job_Match__c m : ms) {
            people.add(m.Candidate_Name__c);
            if (m.Final_Score__c != null && m.Final_Score__c >= MIN_STRONG) {
                strong++;
                withStrong.add(m.Opportunity_Name__c);
                if (m.LinkedIn_Match_Score__c != null) strongVerified++;
            }
        }
        Tile t = new Tile('jobs', 'Open jobs', String.valueOf(jobs.size()), (jobs.size() - withStrong.size()) + ' without a 70+');
        if (jobs.size() > withStrong.size()) t.tone = 'warn';
        v.tiles.add(t);
        v.tiles.add(new Tile('best', 'Candidates matched', String.valueOf(people.size()), 'across ' + jobs.size() + ' jobs'));
        t = new Tile('strong', 'Strong 70+', String.valueOf(strong), strongVerified + ' LinkedIn-verified');
        if (strong > 0) t.tone = 'good';
        v.tiles.add(t);

        Integer presented = 0, awaiting = 0, selected = 0, joined = 0, clientInterviews = 0;
        Date qStart = quarterStart(Date.today());
        Datetime now = Datetime.now();
        for (Presented_Candidate__c p : presentedForClient(a.Id)) {
            if (AFTER_PRESENTED.contains(p.Status__c) || p.Presented_To_Client__c == true) presented++;
            if (p.Status__c == 'Presented' || p.Client_Interview_Result__c == 'Awaiting Feedback') awaiting++;
            if (p.Client_Interview_Date_Time__c != null && p.Client_Interview_Date_Time__c >= now && p.Client_Interview_Date_Time__c <= now.addDays(7)) clientInterviews++;
            if (p.LastModifiedDate.date() >= qStart) {
                if (p.Status__c == 'Selected') selected++;
                if (p.Status__c == 'Joined') joined++;
            }
        }
        v.tiles.add(new Tile('presented', 'Presented', String.valueOf(presented), awaiting + ' awaiting feedback'));
        v.tiles.add(new Tile('interviews', 'Client interviews', String.valueOf(clientInterviews), 'next 7 days'));
        t = new Tile('selected', 'Selected / joined', selected + ' / ' + joined, 'this quarter');
        if (selected + joined > 0) t.tone = 'good';
        v.tiles.add(t);

        List<Step> allSteps = new List<Step>();
        for (List<Step> l : jobSteps(new List<Id>(jobIds)).values()) allSteps.addAll(l);
        v.tiles.add(checklistTile('checklist', 'Job checklist', allSteps));
        v.tiles.add(chatterTile(new Set<Id>{ a.Id }));
        v.defaultTile = 'jobs';
    }

    // ------------------------------------------------------------------ panels

    /**
     * Match rows for a panel. filter: all, strong, shortlist (50+), unverified (50+ without LinkedIn), review, conflicts.
     * Context: job (or jobId) -> that job; candidate -> their jobs; client -> the client's open jobs; tab -> all open jobs.
     */
    @AuraEnabled
    public static List<MatchRow> getMatches(Id contextId, Id jobId, String filter) {
        try {
            String mode = modeOf(contextId);
            Set<Id> jobIds;
            Set<Id> candidateIds;
            if (mode == 'job') jobIds = new Set<Id>{ contextId };
            else if (jobId != null && mode != 'candidate') jobIds = new Set<Id>{ jobId };
            else if (mode == 'candidate') candidateIds = new Set<Id>{ contextId };
            else jobIds = idsOf(openJobs(mode == 'client' ? contextId : null));

            List<Job_Match__c> ms = matchesFor(jobIds, candidateIds);
            Map<String, Presented_Candidate__c> presented = presentedByPair(ms);
            List<MatchRow> out = new List<MatchRow>();
            for (Job_Match__c m : ms) {
                if (!passes(m, filter)) continue;
                MatchRow r = row(m);
                Presented_Candidate__c p = presented.get(pairKey(m.Candidate_Name__c, m.Opportunity_Name__c));
                r.stage = p != null ? p.Status__c : 'Matched';
                out.add(r);
                if (out.size() >= ROW_LIMIT) break;
            }
            annotate(out, ms);
            out.sort(new RankOrder());
            return out;
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'getMatches');
            throw aura(CmErrors.friendly('Could not load the matches', e));
        }
    }

    static Boolean passes(Job_Match__c m, String filter) {
        if (String.isBlank(filter) || filter == 'all') return true;
        if (filter == 'strong') return m.Final_Score__c != null && m.Final_Score__c >= MIN_STRONG;
        if (filter == 'shortlist') return m.Final_Score__c != null && m.Final_Score__c >= MIN_SHORTLIST;
        if (filter == 'unverified') return m.Match_Score__c != null && m.Match_Score__c >= MIN_SHORTLIST && m.LinkedIn_Match_Score__c == null;
        if (filter == 'review') return REVIEW_VERDICTS.contains(m.Score_Verdict__c) && m.Reviewed_On__c == null;
        if (filter == 'conflicts') return REVIEW_VERDICTS.contains(m.Score_Verdict__c);
        return true;
    }

    /** Open jobs (tab) or a client's open jobs, with counts and job checklist progress. */
    @AuraEnabled
    public static List<JobRow> getJobs(Id clientId) {
        try {
            List<Opportunity> jobs = openJobs(clientId);
            Map<Id, JobRow> rows = new Map<Id, JobRow>();
            for (Opportunity o : jobs) {
                JobRow r = new JobRow();
                r.id = o.Id;
                r.name = o.Name;
                r.client = o.Account?.Name;
                r.created = o.CreatedDate.date();
                rows.put(o.Id, r);
            }
            for (Job_Match__c m : matchesFor(rows.keySet(), null)) {
                JobRow r = rows.get(m.Opportunity_Name__c);
                r.matched++;
                if (m.Final_Score__c != null && m.Final_Score__c >= MIN_STRONG) r.strong++;
                if (m.Final_Score__c != null && (r.best == null || m.Final_Score__c > r.best)) {
                    r.best = m.Final_Score__c;
                    r.bestVerdict = m.Score_Verdict__c == null ? 'Unverified' : m.Score_Verdict__c;
                }
            }
            for (Presented_Candidate__c p : [SELECT Opportunity__c, Status__c, Presented_To_Client__c FROM Presented_Candidate__c
                                             WHERE Opportunity__c IN :rows.keySet()]) {
                if (AFTER_PRESENTED.contains(p.Status__c) || p.Presented_To_Client__c == true) rows.get(p.Opportunity__c).presented++;
            }
            Map<Id, List<Step>> steps = jobSteps(new List<Id>(rows.keySet()));
            for (JobRow r : rows.values()) {
                for (Step s : steps.get(r.id)) {
                    r.stepsTotal++;
                    if (s.done) r.stepsDone++;
                    else if (r.nextStep == null) r.nextStep = s.label;
                }
            }
            return rows.values();
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'getJobs');
            throw aura(CmErrors.friendly('Could not load the jobs', e));
        }
    }

    /** Candidate checklist (candidateId + jobId), job checklist (jobId only), or the tab's due list (both null). */
    @AuraEnabled
    public static List<Step> getChecklist(Id candidateId, Id jobId) {
        try {
            if (candidateId != null && jobId != null) return candidateSteps(candidateId, jobId);
            if (jobId != null) return jobSteps(new List<Id>{ jobId }).get(jobId);
            return dueSteps(matchesFor(idsOf(openJobs(null)), null));
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'getChecklist');
            throw aura(CmErrors.friendly('Could not load the checklist', e));
        }
    }

    /** Ticks or unticks a manual step. Steps ticked from data (auto) cannot be unticked here. */
    @AuraEnabled
    public static void setStep(Id candidateId, Id jobId, String stepKey, Boolean done, String note) {
        if (jobId == null || String.isBlank(stepKey)) throw aura('Choose a job first.');
        Hiring_Checklist_Step__mdt def = Hiring_Checklist_Step__mdt.getInstance(stepKey);
        if (def == null) throw aura('Unknown checklist step: ' + stepKey);
        String level = candidateId == null ? 'Job' : 'Candidate';
        Hiring_Checklist_Item__c it = new Hiring_Checklist_Item__c(
            Unique_Key__c = itemKey(candidateId, jobId, stepKey),
            Candidate__c = candidateId, Job__c = jobId, Step_Key__c = stepKey, Step_Label__c = def.MasterLabel,
            Level__c = level, Done__c = done == true, Auto_Done__c = false,
            Done_By__c = done == true ? UserInfo.getUserId() : null,
            Done_On__c = done == true ? Datetime.now() : null);
        if (note != null) it.Note__c = note.left(255);
        try {
            upsert it Unique_Key__c;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'setStep');
            throw aura(CmErrors.friendly('Could not save the step', e));
        }
    }

    @AuraEnabled
    public static List<Post> getFeed(Id contextId, Id jobId) {
        try {
            Set<Id> parents = new Set<Id>();
            String mode = modeOf(contextId);
            if (mode == 'tab') {
                Set<Id> jobIds = jobId != null ? new Set<Id>{ jobId } : idsOf(openJobs(null));
                parents.addAll(jobIds);
                for (Job_Match__c m : matchesFor(jobIds, null)) {
                    parents.add(m.Candidate_Name__c);
                }
            } else {
                parents.add(contextId);
            }
            return posts(parents, mode == 'tab' ? 30 : 20);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'getFeed');
            throw aura(CmErrors.friendly('Could not load Chatter', e));
        }
    }

    /** Posts to the record's own Chatter feed (the same feed as the record page). mentionUserId is optional. */
    @AuraEnabled
    public static void postToFeed(Id parentId, String text, Id mentionUserId) {
        if (parentId == null || String.isBlank(text)) throw aura('Write something to post.');
        try {
            if (mentionUserId == null || Test.isRunningTest()) {
                insert new FeedItem(ParentId = parentId, Body = text.left(10000), Type = 'TextPost');
                return;
            }
            ConnectApi.FeedItemInput input = new ConnectApi.FeedItemInput();
            input.subjectId = parentId;
            input.feedElementType = ConnectApi.FeedElementType.FeedItem;
            input.body = new ConnectApi.MessageBodyInput();
            input.body.messageSegments = new List<ConnectApi.MessageSegmentInput>();
            ConnectApi.MentionSegmentInput mention = new ConnectApi.MentionSegmentInput();
            mention.id = mentionUserId;
            input.body.messageSegments.add(mention);
            ConnectApi.TextSegmentInput body = new ConnectApi.TextSegmentInput();
            body.text = ' ' + text;
            input.body.messageSegments.add(body);
            ConnectApi.ChatterFeeds.postFeedElement(Network.getNetworkId(), input);
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'postToFeed');
            throw aura(CmErrors.friendly('Could not post', e));
        }
    }

    /** kind: interviews, pipeline, presented, documents, activity, selected */
    @AuraEnabled
    public static List<Item> getItems(Id contextId, Id jobId, String kind) {
        try {
            String mode = modeOf(contextId);
            if (kind == 'documents') return files(contextId);
            if (kind == 'activity') return activities(contextId, 50);
            if (kind == 'interviews' && mode == 'client') return clientInterviews(contextId);
            if (kind == 'interviews') return interviews(mode, contextId, jobId);
            if (kind == 'pipeline' || kind == 'presented' || kind == 'selected') return presentedItems(mode, contextId, kind);
            return new List<Item>();
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'getItems');
            throw aura(CmErrors.friendly('Could not load this list', e));
        }
    }

    @AuraEnabled
    public static Automation getAutomation() {
        try {
            Automation a = automation();
            for (Job_Match__c m : [SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity_Name__c, Opportunity_Name__r.Name,
                                          Match_Score__c, LinkedIn_Match_Score__c, Final_Score__c, Score_Verdict__c, Verdict_Reasons__c,
                                          Explanation__c, Skills_Matched__c, Skills_Missing__c, Match_Status__c, Error_Message__c, Reviewed_On__c,
                                          Candidate_Name__r.Designation__c, Candidate_Name__r.Years_of_Experience__c, Candidate_Name__r.Current_Location__c
                                   FROM Job_Match__c WHERE Match_Status__c = 'Error' ORDER BY LastModifiedDate DESC LIMIT 20]) {
                MatchRow r = row(m);
                r.explanation = m.Error_Message__c;
                a.errorRows.add(r);
            }
            return a;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'getAutomation');
            throw aura(CmErrors.friendly('Could not load automations', e));
        }
    }

    // ------------------------------------------------------------------ actions

    @AuraEnabled
    public static void markReviewed(Id matchId, String note) {
        Job_Match__c m = [SELECT Id, Candidate_Name__c, Opportunity_Name__c, Opportunity_Name__r.Name, Score_Verdict__c,
                                 Match_Score__c, LinkedIn_Match_Score__c FROM Job_Match__c WHERE Id = :matchId];
        try {
            update new Job_Match__c(Id = m.Id, Reviewed_On__c = Datetime.now(), Reviewed_By__c = UserInfo.getUserId());
            setStep(m.Candidate_Name__c, m.Opportunity_Name__c, 'C4_Review', true, note);
            String text = 'Score reviewed for ' + m.Opportunity_Name__r.Name + ': ' + (m.Score_Verdict__c == null ? 'Unverified' : m.Score_Verdict__c)
                + ' (Resume ' + fmt(m.Match_Score__c) + ', LinkedIn ' + fmt(m.LinkedIn_Match_Score__c) + ').'
                + (String.isBlank(note) ? '' : ' ' + note);
            insert new FeedItem(ParentId = m.Candidate_Name__c, Body = text, Type = 'TextPost');
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'markReviewed');
            throw aura(CmErrors.friendly('Could not mark it reviewed', e));
        }
    }

    /** Logs a completed call on the candidate and ticks Screening call for that job. */
    @AuraEnabled
    public static void logCall(Id candidateId, Id jobId, String subject, String comments) {
        if (candidateId == null) throw aura('Open a candidate first.');
        try {
            insert new Task(WhatId = candidateId, Subject = String.isBlank(subject) ? 'Screening call' : subject.left(255),
                Description = comments, Status = 'Completed', Priority = 'Normal', TaskSubtype = 'Call',
                ActivityDate = Date.today(), OwnerId = UserInfo.getUserId());
            if (jobId != null) setStep(candidateId, jobId, 'C5_Screening', true, null);
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'MatchCenterController', 'logCall');
            throw aura(CmErrors.friendly('Could not log the call', e));
        }
    }

    /** Re-score one job (quick fit for all; AI only where something changed). */
    @AuraEnabled
    public static Boolean rescoreJob(Id jobId) {
        if (jobId == null) throw aura('Choose a job first.');
        return JobMatchController.rescore(jobId);
    }

    /** Shortlist text (Final 70+) for a job; also ticks "Shortlist sent" when markSent is true. */
    @AuraEnabled
    public static String shortlistText(Id jobId, Boolean markSent) {
        if (jobId == null) throw aura('Choose a job first.');
        Opportunity o = [SELECT Name, Account.Name FROM Opportunity WHERE Id = :jobId];
        List<String> lines = new List<String>{ 'Shortlist for ' + o.Name + (o.Account?.Name == null ? '' : ' (' + o.Account.Name + ')'), '' };
        Integer n = 0;
        for (Job_Match__c m : matchesFor(new Set<Id>{ jobId }, null)) {
            if (m.Final_Score__c == null || m.Final_Score__c < MIN_STRONG) continue;
            n++;
            lines.add(n + '. ' + m.Candidate_Name__r.Name + ' - '
                + joinNonBlank(new List<String>{ m.Candidate_Name__r.Designation__c, m.Candidate_Name__r.Years_of_Experience__c, m.Candidate_Name__r.Current_Location__c }, ', ')
                + ' - fit ' + fmt(m.Final_Score__c)
                + (m.LinkedIn_Match_Score__c != null ? ' (LinkedIn checked)' : ''));
        }
        if (n == 0) throw aura('No candidate has a Final score of 70 or more for this job yet.');
        if (markSent == true) setStep(null, jobId, 'J4_Shortlist', true, n + ' candidates');
        return String.join(lines, '\n');
    }

    // ------------------------------------------------------------------ checklist engine

    static List<Hiring_Checklist_Step__mdt> stepDefs(String level) {
        List<Hiring_Checklist_Step__mdt> out = new List<Hiring_Checklist_Step__mdt>();
        for (Hiring_Checklist_Step__mdt d : Hiring_Checklist_Step__mdt.getAll().values()) {
            if (d.Active__c && d.Level__c == level) out.add(d);
        }
        // sort by Sort_Order__c (custom metadata getAll has no order)
        for (Integer i = 1; i < out.size(); i++) {
            Hiring_Checklist_Step__mdt cur = out[i];
            Integer j = i - 1;
            while (j >= 0 && nz(out[j].Sort_Order__c) > nz(cur.Sort_Order__c)) { out[j + 1] = out[j]; j--; }
            out[j + 1] = cur;
        }
        return out;
    }

    @TestVisible
    static List<Step> candidateSteps(Id candidateId, Id jobId) {
        return candidateStepsFor(new List<Job_Match__c>{ matchOrStub(candidateId, jobId) }).values()[0];
    }

    static Job_Match__c matchOrStub(Id candidateId, Id jobId) {
        List<Job_Match__c> ms = [SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity_Name__c, Opportunity_Name__r.Name,
                                        CreatedDate, LinkedIn_Scored_On__c, Score_Verdict__c, Reviewed_On__c, Final_Score__c
                                 FROM Job_Match__c WHERE Candidate_Name__c = :candidateId AND Opportunity_Name__c = :jobId
                                 ORDER BY CreatedDate DESC LIMIT 1];
        if (!ms.isEmpty()) return ms[0];
        return new Job_Match__c(Candidate_Name__c = candidateId, Opportunity_Name__c = jobId);
    }

    /** One list of candidate steps per match (key: pairKey). */
    static Map<String, List<Step>> candidateStepsFor(List<Job_Match__c> ms) {
        Map<String, List<Step>> out = new Map<String, List<Step>>();
        if (ms.isEmpty()) return out;
        Set<Id> cands = new Set<Id>(), jobs = new Set<Id>();
        for (Job_Match__c m : ms) { cands.add(m.Candidate_Name__c); jobs.add(m.Opportunity_Name__c); }

        Map<Id, Account> accts = new Map<Id, Account>([SELECT Id, Name, LinkedIn_Consent__c, LinkedIn_Status__c FROM Account WHERE Id IN :cands]);
        Map<Id, String> jobNames = new Map<Id, String>();
        for (Opportunity o : [SELECT Id, Name FROM Opportunity WHERE Id IN :jobs]) jobNames.put(o.Id, o.Name);
        Set<Id> hasFile = new Set<Id>();
        for (ContentDocumentLink l : [SELECT LinkedEntityId FROM ContentDocumentLink WHERE LinkedEntityId IN :cands]) hasFile.add(l.LinkedEntityId);
        Set<String> interviewed = new Set<String>();
        for (Interview__c i : [SELECT Candidate_Name__c, Opportunity__c FROM Interview__c WHERE Candidate_Name__c IN :cands AND Opportunity__c IN :jobs]) {
            interviewed.add(pairKey(i.Candidate_Name__c, i.Opportunity__c));
        }
        Map<String, Presented_Candidate__c> pcs = new Map<String, Presented_Candidate__c>();
        for (Presented_Candidate__c p : [SELECT Id, Candidate_Name__c, Opportunity__c, Status__c, Presented_To_Client__c,
                                                Client_Interview_Date_Time__c, Client_Interview_Result__c
                                         FROM Presented_Candidate__c WHERE Candidate_Name__c IN :cands AND Opportunity__c IN :jobs
                                         ORDER BY LastModifiedDate ASC]) {
            pcs.put(pairKey(p.Candidate_Name__c, p.Opportunity__c), p);
        }
        Map<String, Hiring_Checklist_Item__c> items = new Map<String, Hiring_Checklist_Item__c>();
        for (Hiring_Checklist_Item__c it : [SELECT Unique_Key__c, Done__c, Done_On__c, Done_By__r.Name, Note__c FROM Hiring_Checklist_Item__c
                                            WHERE Level__c = 'Candidate' AND Candidate__c IN :cands AND Job__c IN :jobs]) {
            items.put(it.Unique_Key__c, it);
        }
        List<Hiring_Checklist_Step__mdt> defs = stepDefs('Candidate');
        for (Job_Match__c m : ms) {
            String pk = pairKey(m.Candidate_Name__c, m.Opportunity_Name__c);
            Account a = accts.get(m.Candidate_Name__c);
            Presented_Candidate__c p = pcs.get(pk);
            Date base = m.CreatedDate == null ? Date.today() : m.CreatedDate.date();
            List<Step> steps = new List<Step>();
            for (Hiring_Checklist_Step__mdt d : defs) {
                Step s = baseStep(d, items.get(itemKey(m.Candidate_Name__c, m.Opportunity_Name__c, d.DeveloperName)), base);
                s.candidateId = m.Candidate_Name__c;
                s.candidateName = a?.Name;
                s.jobId = m.Opportunity_Name__c;
                s.jobName = jobNames.get(m.Opportunity_Name__c);
                s.matchId = m.Id;
                s.presentedId = p?.Id;
                String rule = d.Auto_Rule__c;
                Boolean auto = false;
                if (rule == 'RESUME') auto = hasFile.contains(m.Candidate_Name__c);
                else if (rule == 'CONSENT') auto = a != null && a.LinkedIn_Consent__c == true;
                else if (rule == 'LINKEDIN') auto = m.LinkedIn_Scored_On__c != null;
                else if (rule == 'REVIEWED') auto = m.Reviewed_On__c != null || m.Score_Verdict__c == 'Consistent' || m.Score_Verdict__c == 'LinkedIn stronger';
                else if (rule == 'INTERNAL_INTERVIEW') auto = interviewed.contains(pk);
                else applyPresentedRule(s, rule, p == null ? new List<Presented_Candidate__c>() : new List<Presented_Candidate__c>{ p });
                if (auto) markAuto(s);
                finish(s);
                steps.add(s);
            }
            out.put(pk, steps);
        }
        return out;
    }

    @TestVisible
    static Map<Id, List<Step>> jobSteps(List<Id> jobIds) {
        Map<Id, List<Step>> out = new Map<Id, List<Step>>();
        if (jobIds == null || jobIds.isEmpty()) return out;
        Map<Id, Opportunity> jobs = new Map<Id, Opportunity>([SELECT Id, Name, CreatedDate, Job_Description__c FROM Opportunity WHERE Id IN :jobIds]);
        Set<Id> matched = new Set<Id>();
        for (AggregateResult ar : [SELECT Opportunity_Name__c j FROM Job_Match__c WHERE Opportunity_Name__c IN :jobIds AND Match_Key__c != null GROUP BY Opportunity_Name__c]) {
            matched.add((Id) ar.get('j'));
        }
        Map<Id, List<Presented_Candidate__c>> pcs = new Map<Id, List<Presented_Candidate__c>>();
        for (Presented_Candidate__c p : [SELECT Id, Opportunity__c, Status__c, Presented_To_Client__c, Client_Interview_Date_Time__c, Client_Interview_Result__c
                                         FROM Presented_Candidate__c WHERE Opportunity__c IN :jobIds]) {
            if (!pcs.containsKey(p.Opportunity__c)) pcs.put(p.Opportunity__c, new List<Presented_Candidate__c>());
            pcs.get(p.Opportunity__c).add(p);
        }
        Map<String, Hiring_Checklist_Item__c> items = new Map<String, Hiring_Checklist_Item__c>();
        for (Hiring_Checklist_Item__c it : [SELECT Unique_Key__c, Done__c, Done_On__c, Done_By__r.Name, Note__c FROM Hiring_Checklist_Item__c
                                            WHERE Level__c = 'Job' AND Job__c IN :jobIds]) {
            items.put(it.Unique_Key__c, it);
        }
        List<Hiring_Checklist_Step__mdt> defs = stepDefs('Job');
        for (Id jid : jobIds) {
            Opportunity o = jobs.get(jid);
            if (o == null) continue;
            List<Step> steps = new List<Step>();
            List<Presented_Candidate__c> plist = pcs.containsKey(jid) ? pcs.get(jid) : new List<Presented_Candidate__c>();
            for (Hiring_Checklist_Step__mdt d : defs) {
                Step s = baseStep(d, items.get(itemKey(null, jid, d.DeveloperName)), o.CreatedDate.date());
                s.jobId = jid;
                s.jobName = o.Name;
                String rule = d.Auto_Rule__c;
                if (rule == 'JD') { if (String.isNotBlank(o.Job_Description__c)) markAuto(s); }
                else if (rule == 'MATCHING') { if (matched.contains(jid)) markAuto(s); }
                else applyPresentedRule(s, rule, plist);
                finish(s);
                steps.add(s);
            }
            out.put(jid, steps);
        }
        return out;
    }

    static void applyPresentedRule(Step s, String rule, List<Presented_Candidate__c> plist) {
        if (String.isBlank(rule)) return;
        for (Presented_Candidate__c p : plist) {
            Boolean hit = false;
            if (rule == 'PRESENTED') hit = p.Presented_To_Client__c == true || AFTER_PRESENTED.contains(p.Status__c);
            else if (rule == 'CLIENT_INTERVIEW') hit = p.Client_Interview_Date_Time__c != null || AFTER_CLIENT_INTERVIEW.contains(p.Status__c);
            else if (rule == 'FEEDBACK') hit = String.isNotBlank(p.Client_Interview_Result__c) && p.Client_Interview_Result__c != 'Awaiting Feedback';
            else if (rule == 'SELECTED') hit = p.Status__c == 'Selected' || p.Status__c == 'Joined';
            else if (rule == 'JOINED') hit = p.Status__c == 'Joined';
            if (hit) { markAuto(s); return; }
        }
    }

    static Step baseStep(Hiring_Checklist_Step__mdt d, Hiring_Checklist_Item__c it, Date base) {
        Step s = new Step();
        s.key = d.DeveloperName;
        s.label = d.MasterLabel;
        s.action = d.Action__c;
        if (d.Due_Days__c != null && base != null) s.due = base.addDays(d.Due_Days__c.intValue());
        if (it != null) {
            s.done = it.Done__c;
            s.doneOn = it.Done_On__c;
            s.doneBy = it.Done_By__r?.Name;
            s.note = it.Note__c;
        }
        return s;
    }

    static void markAuto(Step s) {
        if (s.done) return; // a person already ticked it; keep their name
        s.done = true;
        s.auto = true;
    }

    static void finish(Step s) {
        if (!s.done && s.due != null) {
            s.overdue = s.due < Date.today();
            s.dueToday = s.due == Date.today();
        }
    }

    /** Due or overdue manual steps for the 50+ matches (tab "Checklist due"). */
    static List<Step> dueSteps(List<Job_Match__c> ms) {
        List<Job_Match__c> shortlist = new List<Job_Match__c>();
        for (Job_Match__c m : ms) if (m.Final_Score__c != null && m.Final_Score__c >= MIN_SHORTLIST) shortlist.add(m);
        List<Step> out = new List<Step>();
        for (List<Step> steps : candidateStepsFor(shortlist).values()) {
            for (Step s : steps) {
                if (s.overdue || s.dueToday) { out.add(s); break; } // only the first open due step per candidate and job
            }
        }
        return out;
    }

    static Tile checklistTile(String key, String label, List<Step> steps) {
        Integer done = 0, overdue = 0;
        for (Step s : steps) { if (s.done) done++; if (s.overdue) overdue++; }
        Tile t = new Tile(key, label, done + ' / ' + steps.size(), overdue > 0 ? overdue + ' overdue' : (steps.isEmpty() ? 'no job chosen' : 'steps done'));
        t.progress = steps.isEmpty() ? 0 : Math.round(100.0 * done / steps.size());
        if (overdue > 0) { t.badge = overdue; t.tone = 'warn'; }
        return t;
    }

    // ------------------------------------------------------------------ data helpers

    static List<Opportunity> openJobs(Id clientId) {
        String q = 'SELECT Id, Name, CreatedDate, Account.Name FROM Opportunity WHERE RecordType.DeveloperName = \'Resourcing\' AND IsClosed = false';
        if (clientId != null) q += ' AND AccountId = :clientId';
        q += ' ORDER BY CreatedDate DESC LIMIT 200';
        return Database.query(q);
    }

    static List<Job_Match__c> matchesFor(Set<Id> jobIds, Set<Id> candidateIds) {
        String q = 'SELECT Id, CreatedDate, Candidate_Name__c, Candidate_Name__r.Name, Candidate_Name__r.Designation__c, '
            + 'Candidate_Name__r.Years_of_Experience__c, Candidate_Name__r.Current_Location__c, '
            + 'Opportunity_Name__c, Opportunity_Name__r.Name, Match_Score__c, LinkedIn_Match_Score__c, Final_Score__c, '
            + 'Score_Verdict__c, Verdict_Reasons__c, Explanation__c, Skills_Matched__c, Skills_Missing__c, Match_Status__c, '
            + 'Error_Message__c, Reviewed_On__c, LinkedIn_Scored_On__c, AI_Fit_Score__c, Quick_Fit_Score__c, '
            + 'Candidate_Name__r.Status__c, Candidate_Name__r.Availability_for_New_Project__c, Candidate_Name__r.Phone '
            + 'FROM Job_Match__c WHERE Match_Key__c != null AND Candidate_Name__c != null'; // CM-TC-016: no blank rows for deleted candidates
        if (jobIds != null) q += ' AND Opportunity_Name__c IN :jobIds';
        if (candidateIds != null) q += ' AND Candidate_Name__c IN :candidateIds';
        q += ' ORDER BY Final_Score__c DESC NULLS LAST, Match_Score__c DESC NULLS LAST LIMIT 2000';
        return Database.query(q);
    }

    // ---------------------------------------------------------------- 22-12-2026: pipeline, pool and duplicates

    /** Same list as JobMatchEngine.AVAILABLE: blank or one of these is in the matching pool. */
    @TestVisible
    static final Set<String> AVAILABLE_VALUES = new Set<String>{ 'Immediately Available', 'Available in 1 Week', 'Available in 2 Weeks' };
    /** Presented statuses that mean the person is in process or taken on that job. */
    static final Set<String> ACTIVE_ELSEWHERE = new Set<String>{ 'Presented', 'Client Interview Scheduled', 'Client Interview Completed', 'Selected', 'Joined' };
    static final Set<String> TAKEN = new Set<String>{ 'Selected', 'Joined' };

    @TestVisible
    static String unavailableReason(String status, String availability) {
        if (status == 'Blacklist') return 'Blacklisted';
        if (status == 'Inactive') return 'Inactive';
        if (String.isNotBlank(availability) && !AVAILABLE_VALUES.contains(availability)) return 'Not available';
        return null;
    }

    static void annotate(List<MatchRow> rows, List<Job_Match__c> ms) {
        if (rows.isEmpty()) return;
        Map<Id, Job_Match__c> byId = new Map<Id, Job_Match__c>(ms);
        Set<Id> cands = new Set<Id>();
        for (MatchRow r : rows) {
            cands.add(r.candidateId);
            r.notes = new List<String>();
            Job_Match__c m = byId.get(r.id);
            if (m == null) continue;
            r.unavailable = unavailableReason(m.Candidate_Name__r?.Status__c, m.Candidate_Name__r?.Availability_for_New_Project__c);
            r.aiChecked = m.AI_Fit_Score__c != null;
            r.quickFit = m.Quick_Fit_Score__c;
            r.takenElsewhere = false;
        }
        // open interviews (this job and other jobs)
        Map<Id, List<Interview__c>> ivBy = new Map<Id, List<Interview__c>>();
        for (Interview__c iv : [SELECT Candidate_Name__c, Opportunity__c, Opportunity__r.Name, Scheduled_Date_Time__c
                                FROM Interview__c WHERE Candidate_Name__c IN :cands AND Interview_Stage__c IN :InterviewService.OPEN_STAGES
                                ORDER BY Scheduled_Date_Time__c ASC NULLS LAST LIMIT 2000]) {
            if (!ivBy.containsKey(iv.Candidate_Name__c)) ivBy.put(iv.Candidate_Name__c, new List<Interview__c>());
            ivBy.get(iv.Candidate_Name__c).add(iv);
        }
        // the person's place on other jobs
        Map<Id, List<Presented_Candidate__c>> pcBy = new Map<Id, List<Presented_Candidate__c>>();
        for (Presented_Candidate__c pc : [SELECT Candidate_Name__c, Opportunity__c, Opportunity__r.Name, Opportunity__r.Account.Name, Status__c
                                          FROM Presented_Candidate__c WHERE Candidate_Name__c IN :cands AND Status__c IN :ACTIVE_ELSEWHERE
                                          ORDER BY LastModifiedDate DESC LIMIT 2000]) {
            if (!pcBy.containsKey(pc.Candidate_Name__c)) pcBy.put(pc.Candidate_Name__c, new List<Presented_Candidate__c>());
            pcBy.get(pc.Candidate_Name__c).add(pc);
        }
        // same phone = possible duplicate person (last 10 digits)
        Map<String, List<MatchRow>> byPhone = new Map<String, List<MatchRow>>();
        Set<String> seenPair = new Set<String>();
        for (MatchRow r : rows) {
            Job_Match__c m = byId.get(r.id);
            String key = phoneKey(m == null ? null : m.Candidate_Name__r?.Phone);
            if (key == null || seenPair.contains(key + r.candidateId)) continue;
            seenPair.add(key + r.candidateId);
            if (!byPhone.containsKey(key)) byPhone.put(key, new List<MatchRow>());
            byPhone.get(key).add(r);
        }
        Map<Id, String> dupName = new Map<Id, String>();
        for (List<MatchRow> same : byPhone.values()) {
            if (same.size() < 2) continue;
            for (MatchRow a : same) for (MatchRow b : same) {
                if (a.candidateId != b.candidateId && !dupName.containsKey(a.candidateId)) dupName.put(a.candidateId, b.candidateName);
            }
        }
        for (MatchRow r : rows) {
            if (dupName.containsKey(r.candidateId)) r.duplicateOf = 'Same phone as ' + dupName.get(r.candidateId) + ' · possible duplicate';
            for (Interview__c iv : ivBy.containsKey(r.candidateId) ? ivBy.get(r.candidateId) : new List<Interview__c>()) {
                String onDay = iv.Scheduled_Date_Time__c == null ? '' : ' · ' + iv.Scheduled_Date_Time__c.format('d MMM');
                if (iv.Opportunity__c == r.jobId) { if (r.interviewHere == null) r.interviewHere = 'Interview booked' + onDay; }
                else r.notes.add('Interview' + onDay + ' · ' + iv.Opportunity__r?.Name);
            }
            for (Presented_Candidate__c pc : pcBy.containsKey(r.candidateId) ? pcBy.get(r.candidateId) : new List<Presented_Candidate__c>()) {
                if (pc.Opportunity__c == r.jobId) continue;
                String client = pc.Opportunity__r?.Account?.Name;
                r.notes.add(pc.Status__c + ' · ' + pc.Opportunity__r?.Name + (String.isBlank(client) ? '' : ' (' + client + ')'));
                if (TAKEN.contains(pc.Status__c)) r.takenElsewhere = true;
            }
            if (r.notes.size() > 3) r.notes = new List<String>{ r.notes[0], r.notes[1], r.notes[2] };
        }
    }

    static String phoneKey(String phone) {
        String d = phone == null ? '' : phone.replaceAll('[^0-9]', '');
        return d.length() < 8 ? null : d.right(10);
    }

    /** Stable order for equal scores: AI-checked first, then higher quick fit, then name (QA SM-L-012). */
    public class RankOrder implements System.Comparator<MatchRow> {
        public Integer compare(MatchRow a, MatchRow b) {
            Integer c = cmp(b.finalScore != null ? b.finalScore : b.resumeScore, a.finalScore != null ? a.finalScore : a.resumeScore);
            if (c == 0) c = (b.aiChecked == true ? 1 : 0) - (a.aiChecked == true ? 1 : 0);
            if (c == 0) c = cmp(b.quickFit, a.quickFit);
            if (c == 0) c = (a.candidateName == null ? '' : a.candidateName).compareTo(b.candidateName == null ? '' : b.candidateName);
            if (c == 0) c = String.valueOf(a.id).compareTo(String.valueOf(b.id));
            return c;
        }
        Integer cmp(Decimal x, Decimal y) {
            Decimal a = x == null ? -1 : x, b = y == null ? -1 : y;
            return a == b ? 0 : (a > b ? 1 : -1);
        }
    }

    static MatchRow row(Job_Match__c m) {
        MatchRow r = new MatchRow();
        r.id = m.Id;
        r.candidateId = m.Candidate_Name__c;
        r.candidateName = m.Candidate_Name__r?.Name;
        r.designation = m.Candidate_Name__r?.Designation__c;
        r.experience = m.Candidate_Name__r?.Years_of_Experience__c;
        r.location = m.Candidate_Name__r?.Current_Location__c;
        r.jobId = m.Opportunity_Name__c;
        r.jobName = m.Opportunity_Name__r?.Name;
        r.resumeScore = m.Match_Score__c;
        r.linkedInScore = m.LinkedIn_Match_Score__c;
        r.finalScore = m.Final_Score__c;
        r.verdict = m.Score_Verdict__c == null ? 'Unverified' : m.Score_Verdict__c;
        r.reasons = m.Verdict_Reasons__c;
        r.explanation = m.Explanation__c;
        r.matched = m.Skills_Matched__c;
        r.missing = m.Skills_Missing__c;
        r.status = m.Match_Status__c;
        r.reviewed = m.Reviewed_On__c != null;
        return r;
    }

    static Map<String, Presented_Candidate__c> presentedByPair(List<Job_Match__c> ms) {
        Set<Id> cands = new Set<Id>(), jobs = new Set<Id>();
        for (Job_Match__c m : ms) { cands.add(m.Candidate_Name__c); jobs.add(m.Opportunity_Name__c); }
        Map<String, Presented_Candidate__c> out = new Map<String, Presented_Candidate__c>();
        for (Presented_Candidate__c p : [SELECT Id, Candidate_Name__c, Opportunity__c, Status__c FROM Presented_Candidate__c
                                         WHERE Candidate_Name__c IN :cands AND Opportunity__c IN :jobs ORDER BY LastModifiedDate ASC]) {
            out.put(pairKey(p.Candidate_Name__c, p.Opportunity__c), p);
        }
        return out;
    }

    static List<Presented_Candidate__c> presentedForClient(Id clientId) {
        return [SELECT Id, Name, Candidate_Name__c, Candidate_Name__r.Name, Opportunity__c, Opportunity__r.Name, Status__c,
                       Presented_To_Client__c, Presented_Date__c, Client_Interview_Date_Time__c, Client_Interview_Result__c,
                       Joining_Date__c, LastModifiedDate
                FROM Presented_Candidate__c WHERE Opportunity__r.AccountId = :clientId ORDER BY LastModifiedDate DESC LIMIT :ROW_LIMIT];
    }

    static List<Item> presentedItems(String mode, Id contextId, String kind) {
        List<Presented_Candidate__c> rows;
        if (mode == 'candidate') {
            rows = [SELECT Id, Name, Candidate_Name__c, Candidate_Name__r.Name, Opportunity__c, Opportunity__r.Name, Status__c,
                           Presented_To_Client__c, Presented_Date__c, Client_Interview_Date_Time__c, Client_Interview_Result__c,
                           Joining_Date__c, LastModifiedDate
                    FROM Presented_Candidate__c WHERE Candidate_Name__c = :contextId ORDER BY LastModifiedDate DESC LIMIT :ROW_LIMIT];
        } else if (mode == 'client') {
            rows = presentedForClient(contextId);
        } else {
            return new List<Item>();
        }
        List<Item> out = new List<Item>();
        for (Presented_Candidate__c p : rows) {
            if (kind == 'presented' && !(AFTER_PRESENTED.contains(p.Status__c) || p.Presented_To_Client__c == true)) continue;
            if (kind == 'selected' && p.Status__c != 'Selected' && p.Status__c != 'Joined') continue;
            Item i = new Item();
            i.id = p.Id;
            i.kind = 'Presented';
            i.title = mode == 'candidate' ? p.Opportunity__r?.Name : p.Candidate_Name__r?.Name;
            i.status = p.Status__c;
            List<String> bits = new List<String>();
            if (p.Presented_Date__c != null) bits.add('presented ' + p.Presented_Date__c.format());
            if (p.Client_Interview_Date_Time__c != null) bits.add('client interview ' + p.Client_Interview_Date_Time__c.format('dd-MM HH:mm'));
            if (String.isNotBlank(p.Client_Interview_Result__c)) bits.add('result ' + p.Client_Interview_Result__c);
            if (p.Joining_Date__c != null) bits.add('joining ' + p.Joining_Date__c.format());
            if (mode == 'client') bits.add(p.Opportunity__r?.Name);
            i.detail = joinNonBlank(bits, ' · ');
            i.whenOn = p.LastModifiedDate;
            i.candidateId = p.Candidate_Name__c;
            i.candidateName = p.Candidate_Name__r?.Name;
            i.jobId = p.Opportunity__c;
            i.jobName = p.Opportunity__r?.Name;
            out.add(i);
        }
        return out;
    }

    static List<Item> interviews(String mode, Id contextId, Id jobId) {
        String q = 'SELECT Id, Name, Candidate_Name__c, Candidate_Name__r.Name, Opportunity__c, Opportunity__r.Name, Scheduled_Date_Time__c, '
            + 'Interview_Round__c, Interview_Mode__c, Interview_Stage__c, Rating__c FROM Interview__c WHERE ';
        Datetime now = Datetime.now();
        Datetime week = now.addDays(7);
        if (mode == 'candidate') {
            q += 'Candidate_Name__c = :contextId ORDER BY Scheduled_Date_Time__c DESC NULLS LAST';
        } else {
            Id fixedJob = mode == 'job' ? contextId : jobId;
            Set<Id> jobIds = fixedJob != null ? new Set<Id>{ fixedJob } : idsOf(openJobs(null));
            q += 'Opportunity__c IN :jobIds AND Scheduled_Date_Time__c >= :now AND Scheduled_Date_Time__c <= :week ORDER BY Scheduled_Date_Time__c ASC';
            List<Interview__c> rows = Database.query(q + ' LIMIT 200');
            return interviewItems(rows);
        }
        return interviewItems(Database.query(q + ' LIMIT 200'));
    }

    static List<Item> interviewItems(List<Interview__c> rows) {
        List<Item> out = new List<Item>();
        for (Interview__c iv : rows) {
            Item i = new Item();
            i.id = iv.Id;
            i.kind = 'Interview';
            i.title = (iv.Interview_Round__c == null ? 'Interview' : iv.Interview_Round__c) + ' · ' + iv.Candidate_Name__r?.Name;
            i.detail = joinNonBlank(new List<String>{ iv.Opportunity__r?.Name, iv.Interview_Mode__c, iv.Rating__c == null ? null : 'rating ' + iv.Rating__c }, ' · ');
            i.status = iv.Interview_Stage__c;
            i.whenOn = iv.Scheduled_Date_Time__c;
            i.candidateId = iv.Candidate_Name__c;
            i.candidateName = iv.Candidate_Name__r?.Name;
            i.jobId = iv.Opportunity__c;
            i.jobName = iv.Opportunity__r?.Name;
            out.add(i);
        }
        return out;
    }

    static List<Item> clientInterviews(Id clientId) {
        List<Item> out = new List<Item>();
        Datetime now = Datetime.now();
        for (Presented_Candidate__c p : presentedForClient(clientId)) {
            if (p.Client_Interview_Date_Time__c == null || p.Client_Interview_Date_Time__c < now.addDays(-30)) continue;
            Item i = new Item();
            i.id = p.Id;
            i.kind = 'Client interview';
            i.title = p.Candidate_Name__r?.Name;
            i.detail = joinNonBlank(new List<String>{ p.Opportunity__r?.Name, p.Client_Interview_Result__c }, ' · ');
            i.status = p.Status__c;
            i.whenOn = p.Client_Interview_Date_Time__c;
            i.candidateId = p.Candidate_Name__c;
            i.candidateName = p.Candidate_Name__r?.Name;
            i.jobId = p.Opportunity__c;
            i.jobName = p.Opportunity__r?.Name;
            out.add(i);
        }
        return out;
    }

    static List<Item> files(Id recordId) {
        List<Item> out = new List<Item>();
        for (ContentDocumentLink l : [SELECT ContentDocumentId, ContentDocument.Title, ContentDocument.FileExtension,
                                             ContentDocument.ContentSize, ContentDocument.LastModifiedDate
                                      FROM ContentDocumentLink WHERE LinkedEntityId = :recordId
                                      ORDER BY ContentDocument.LastModifiedDate DESC LIMIT 100]) {
            Item i = new Item();
            i.id = l.ContentDocumentId;
            i.kind = 'File';
            i.title = l.ContentDocument.Title;
            i.detail = (l.ContentDocument.FileExtension == null ? '' : l.ContentDocument.FileExtension.toUpperCase() + ' · ')
                + Math.max(1, l.ContentDocument.ContentSize / 1024) + ' KB';
            i.whenOn = l.ContentDocument.LastModifiedDate;
            out.add(i);
        }
        return out;
    }

    @TestVisible
    static List<Item> activities(Id recordId, Integer lim) {
        List<Item> out = new List<Item>();
        for (Task t : [SELECT Id, Subject, Description, Status, TaskSubtype, CreatedDate, ActivityDate, Owner.Name
                       FROM Task WHERE WhatId = :recordId ORDER BY CreatedDate DESC LIMIT :lim]) {
            Item i = new Item();
            i.id = t.Id;
            i.kind = t.TaskSubtype == 'Call' ? 'Call' : (t.TaskSubtype == 'Email' ? 'Email' : 'Task');
            i.title = t.Subject;
            i.detail = joinNonBlank(new List<String>{ t.Owner.Name, t.Description == null ? null : t.Description.left(160) }, ' · ');
            i.status = t.Status;
            i.whenOn = t.CreatedDate;
            out.add(i);
        }
        // Candidate Communication Center (email / WhatsApp sent from Salesforce)
        for (Candidate_Communication__c c : [SELECT Id, Channel__c, Subject__c, Message_Body__c, Delivery_Status__c, Sent_Date__c, CreatedDate
                                             FROM Candidate_Communication__c WHERE Candidate_Account__c = :recordId
                                             ORDER BY CreatedDate DESC LIMIT :lim]) {
            Item i = new Item();
            i.id = c.Id;
            i.kind = c.Channel__c == null ? 'Message' : c.Channel__c;
            i.title = String.isNotBlank(c.Subject__c) ? c.Subject__c : (c.Message_Body__c == null ? '' : c.Message_Body__c.left(80));
            i.status = c.Delivery_Status__c;
            i.whenOn = c.Sent_Date__c != null ? c.Sent_Date__c : c.CreatedDate;
            out.add(i);
        }
        // newest first across both lists
        for (Integer a = 1; a < out.size(); a++) {
            Item cur = out[a];
            Integer b = a - 1;
            while (b >= 0 && out[b].whenOn < cur.whenOn) { out[b + 1] = out[b]; b--; }
            out[b + 1] = cur;
        }
        while (out.size() > lim) out.remove(out.size() - 1);
        return out;
    }

    static Integer communicationCount(Id recordId) {
        return [SELECT COUNT() FROM Candidate_Communication__c WHERE Candidate_Account__c = :recordId];
    }

    static List<Post> posts(Set<Id> parents, Integer lim) {
        List<Post> out = new List<Post>();
        if (parents.isEmpty()) return out;
        Map<Id, String> names = new Map<Id, String>();
        for (FeedItem f : [SELECT Id, ParentId, Parent.Name, Body, CreatedBy.Name, CreatedDate, CommentCount, LikeCount
                           FROM FeedItem WHERE ParentId IN :parents AND Type IN ('TextPost', 'LinkPost', 'ContentPost')
                           ORDER BY CreatedDate DESC LIMIT :lim]) {
            Post p = new Post();
            p.id = f.Id;
            p.parentId = f.ParentId;
            p.parentName = f.Parent.Name;
            p.author = f.CreatedBy.Name;
            p.createdOn = f.CreatedDate;
            p.body = f.Body == null ? '' : f.Body.stripHtmlTags();
            p.comments = f.CommentCount;
            p.likes = f.LikeCount;
            out.add(p);
        }
        return out;
    }

    static Tile chatterTile(Set<Id> parents) {
        Integer week = 0, todayCount = 0;
        Datetime last;
        if (!parents.isEmpty()) {
            Datetime since = Datetime.now().addDays(-7);
            for (FeedItem f : [SELECT CreatedDate FROM FeedItem WHERE ParentId IN :parents AND Type IN ('TextPost', 'LinkPost', 'ContentPost')
                               ORDER BY CreatedDate DESC LIMIT 500]) {
                if (last == null) last = f.CreatedDate;
                if (f.CreatedDate >= since) week++;
                if (f.CreatedDate.date() == Date.today()) todayCount++;
            }
        }
        Tile t = new Tile('chatter', 'Chatter', String.valueOf(week), last == null ? 'no posts yet' : todayCount + ' today · last ' + last.format('dd-MM'));
        if (todayCount > 0) t.badge = todayCount;
        return t;
    }

    static Automation automation() {
        Automation a = new Automation();
        a.nightly = 'Paused';
        try {
            for (CronTrigger c : [SELECT State, NextFireTime FROM CronTrigger WHERE CronJobDetail.Name = :NIGHTLY_JOB LIMIT 1]) {
                a.nightly = c.State == 'WAITING' || c.State == 'ACQUIRED' || c.State == 'EXECUTING' ? 'On' : 'Paused';
                a.nextRun = c.NextFireTime;
            }
        } catch (Exception e) {
            a.nightly = 'Unknown';
        }
        a.aiCallsToday = [SELECT COUNT() FROM Job_Match__c WHERE Match_Status__c = 'AI Scored' AND Scored_On__c = TODAY];
        a.linkedInScoredToday = [SELECT COUNT() FROM Job_Match__c WHERE LinkedIn_Scored_On__c = TODAY AND LinkedIn_AI_Fit__c != null];
        a.costToday = (a.aiCallsToday + a.linkedInScoredToday) * INR_PER_AI_CALL;
        a.waiting = [SELECT COUNT() FROM Job_Match__c WHERE Match_Status__c = 'Waiting for AI'];
        a.errors = [SELECT COUNT() FROM Job_Match__c WHERE Match_Status__c = 'Error'];
        a.fetchesToday = LinkedInFetchController.usedToday();
        a.fetchLimit = LinkedInFetchController.dailyLimit();
        a.running = ![SELECT Id FROM AsyncApexJob WHERE ApexClass.Name IN ('JobMatchJob', 'LinkedInScoreJob')
                      AND Status IN ('Queued', 'Preparing', 'Processing') LIMIT 1].isEmpty();
        return a;
    }

    // ------------------------------------------------------------------ small helpers

    static Set<Id> idsOf(List<SObject> rows) {
        Set<Id> out = new Set<Id>();
        for (SObject r : rows) out.add(r.Id);
        return out;
    }

    @TestVisible
    static String pairKey(Id candidateId, Id jobId) {
        return String.valueOf(candidateId) + '|' + String.valueOf(jobId);
    }

    @TestVisible
    static String itemKey(Id candidateId, Id jobId, String stepKey) {
        return (candidateId == null ? 'J' : String.valueOf(candidateId).left(15)) + '|' + String.valueOf(jobId).left(15) + '|' + stepKey;
    }

    static String nameOf(List<Opportunity> jobs, Id jobId) {
        for (Opportunity o : jobs) if (o.Id == jobId) return o.Name;
        return 'One job';
    }

    @TestVisible
    static String initials(String name) {
        if (String.isBlank(name)) return '?';
        List<String> parts = name.trim().split('\\s+');
        String out = parts[0].left(1);
        if (parts.size() > 1) out += parts[parts.size() - 1].left(1);
        return out.toUpperCase();
    }

    static String joinNonBlank(List<String> parts, String sep) {
        List<String> keep = new List<String>();
        for (String p : parts) if (String.isNotBlank(p)) keep.add(p);
        return String.join(keep, sep);
    }

    static String fmt(Decimal d) {
        return d == null ? '-' : String.valueOf(d.setScale(0));
    }

    static Decimal nz(Decimal d) {
        return d == null ? 0 : d;
    }

    static Date quarterStart(Date d) {
        Integer m = ((d.month() - 1) / 3) * 3 + 1;
        return Date.newInstance(d.year(), m, 1);
    }

    static AuraHandledException aura(String msg) {
        AuraHandledException e = new AuraHandledException(msg);
        e.setMessage(msg);
        return e;
    }
}