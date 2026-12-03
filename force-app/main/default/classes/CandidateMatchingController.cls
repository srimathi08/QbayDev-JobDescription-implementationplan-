/**
 * Candidate Matching tab (03-12-2026). Read-only lists for the new tab, plus one write: presenting a lineup of
 * candidates to the client (creates Presented_Candidate__c records).
 * Everything else the tab does reuses existing components and Apex unchanged (stage path, matches, uploader,
 * intake inbox, Magic Search, LinkedIn fetch, MatchCenterController.getMatches / getAutomation / shortlistText).
 */
public with sharing class CandidateMatchingController {

    public static final Decimal STRONG = 70;
    public static final Decimal ELIGIBLE = 50;
    static final String HOLD_MARK = '(Hold)';
    static final List<String> STAGES = new List<String>{
        'Discovery', 'Qualified', 'Resourcing', 'Internal Eval', 'Cust Eval', 'Negotiate', 'Awaiting', 'Signature'
    };

    // ------------------------------------------------------------------ shapes

    public class JobRow {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String client;
        @AuraEnabled public String stage;
        @AuraEnabled public Boolean onHold;
        @AuraEnabled public String holdReason;
        @AuraEnabled public String priority;
        @AuraEnabled public Integer need;
        @AuraEnabled public String owner;
        @AuraEnabled public Date created;
        @AuraEnabled public Integer ageDays;
        @AuraEnabled public Decimal best;
        @AuraEnabled public Integer eligible;
        @AuraEnabled public Integer strong;
        @AuraEnabled public Integer presented;
        @AuraEnabled public Integer interviews;
    }

    public class Bucket {
        @AuraEnabled public String label;
        @AuraEnabled public Integer count;
        public Bucket(String label, Integer count) {
            this.label = label;
            this.count = count;
        }
    }

    public class PersonRow {
        @AuraEnabled public Id id;
        @AuraEnabled public Id candidateId;
        @AuraEnabled public String candidateName;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public String status;
        @AuraEnabled public Date onDate;
        @AuraEnabled public Datetime whenOn;
        @AuraEnabled public String detail;
        @AuraEnabled public Decimal score;
    }

    public class Overview {
        @AuraEnabled public Integer openJobs = 0;
        @AuraEnabled public Integer onHold = 0;
        @AuraEnabled public Integer positions = 0;
        @AuraEnabled public Integer eligiblePeople = 0;
        @AuraEnabled public Integer strongPeople = 0;
        @AuraEnabled public Integer presented = 0;
        @AuraEnabled public Integer awaitingClient = 0;
        @AuraEnabled public Integer interviewsWeek = 0;
        @AuraEnabled public Integer selected = 0;
        @AuraEnabled public Integer linkedInChecked = 0;
        @AuraEnabled public Integer linkedInToCheck = 0;
        @AuraEnabled public Integer jobsWithoutStrong = 0;
        @AuraEnabled public List<Bucket> stages = new List<Bucket>();
        @AuraEnabled public List<PersonRow> waiting = new List<PersonRow>();
        @AuraEnabled public List<PersonRow> upcoming = new List<PersonRow>();
        @AuraEnabled public List<PersonRow> topMatches = new List<PersonRow>();
    }

    public class Contact2 {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String role;
        @AuraEnabled public Boolean primary;
        @AuraEnabled public String email;
        @AuraEnabled public String phone;
    }

    public class Activity {
        @AuraEnabled public Id id;
        @AuraEnabled public String kind;
        @AuraEnabled public String subject;
        @AuraEnabled public String status;
        @AuraEnabled public String owner;
        @AuraEnabled public Date onDate;
        @AuraEnabled public String detail;
    }

    public class JobExtras {
        @AuraEnabled public List<PersonRow> interviews = new List<PersonRow>();
        @AuraEnabled public List<PersonRow> presented = new List<PersonRow>();
        @AuraEnabled public List<Contact2> contacts = new List<Contact2>();
        @AuraEnabled public List<Activity> activities = new List<Activity>();
        @AuraEnabled public List<String> holdLog = new List<String>();
    }

    // ------------------------------------------------------------------ overview

    @AuraEnabled
    public static Overview getOverview(Boolean mine) {
        try {
            Overview o = new Overview();
            List<Opportunity> jobs = openJobs(mine);
            Set<Id> ids = new Map<Id, Opportunity>(jobs).keySet();
            Map<String, Integer> byStage = new Map<String, Integer>();
            for (String s : STAGES) byStage.put(s, 0);
            for (Opportunity j : jobs) {
                o.openJobs++;
                if (j.Is_On_Hold__c == true) o.onHold++;
                o.positions += j.Resource_Needed__c == null ? 1 : j.Resource_Needed__c.intValue();
                if (byStage.containsKey(j.StageName)) byStage.put(j.StageName, byStage.get(j.StageName) + 1);
            }
            for (String s : STAGES) o.stages.add(new Bucket(s, byStage.get(s)));

            Set<Id> eligibleIds = new Set<Id>();
            Set<Id> strongIds = new Set<Id>();
            Set<Id> checked = new Set<Id>();
            Set<Id> toCheck = new Set<Id>();
            Set<Id> jobsWithStrong = new Set<Id>();
            Set<String> donePairs = presentedPairs(ids);
            for (Job_Match__c m : matches(ids)) {
                Decimal s = score(m);
                if (s == null || s < ELIGIBLE) continue;
                eligibleIds.add(m.Candidate_Name__c);
                if (m.LinkedIn_Match_Score__c != null) checked.add(m.Candidate_Name__c);
                if (s >= STRONG) {
                    strongIds.add(m.Candidate_Name__c);
                    jobsWithStrong.add(m.Opportunity_Name__c);
                    if (o.topMatches.size() < 6 && !donePairs.contains(pair(m.Candidate_Name__c, m.Opportunity_Name__c))) {
                        o.topMatches.add(personFromMatch(m));
                    }
                }
            }
            for (Id c : eligibleIds) if (!checked.contains(c)) toCheck.add(c);
            o.eligiblePeople = eligibleIds.size();
            o.strongPeople = strongIds.size();
            o.linkedInChecked = checked.size();
            o.linkedInToCheck = toCheck.size();
            for (Opportunity j : jobs) if (!jobsWithStrong.contains(j.Id)) o.jobsWithoutStrong++;

            for (Presented_Candidate__c p : presentedFor(ids)) {
                o.presented++;
                if (p.Status__c == 'Presented') {
                    o.awaitingClient++;
                    if (o.waiting.size() < 6) o.waiting.add(personFromPresented(p));
                }
                if (p.Status__c == 'Selected' || p.Status__c == 'Joined') o.selected++;
            }
            Datetime now = System.now();
            for (Interview__c i : interviewsFor(ids, now.addDays(-1), now.addDays(7))) {
                o.interviewsWeek++;
                if (o.upcoming.size() < 6) o.upcoming.add(personFromInterview(i));
            }
            return o;
        } catch (Exception e) {
            throw aura('Could not load the overview: ' + e.getMessage());
        }
    }

    // ------------------------------------------------------------------ jobs

    @AuraEnabled
    public static List<JobRow> getJobs(Boolean mine) {
        try {
            List<Opportunity> jobs = openJobs(mine);
            Set<Id> ids = new Map<Id, Opportunity>(jobs).keySet();
            Map<Id, JobRow> rows = new Map<Id, JobRow>();
            for (Opportunity j : jobs) rows.put(j.Id, jobRow(j));
            for (Job_Match__c m : matches(ids)) {
                JobRow r = rows.get(m.Opportunity_Name__c);
                Decimal s = score(m);
                if (r == null || s == null) continue;
                if (r.best == null || s > r.best) r.best = s;
                if (s >= ELIGIBLE) r.eligible++;
                if (s >= STRONG) r.strong++;
            }
            for (Presented_Candidate__c p : presentedFor(ids)) {
                JobRow r = rows.get(p.Opportunity__c);
                if (r != null) r.presented++;
            }
            for (Interview__c i : interviewsFor(ids, null, null)) {
                JobRow r = rows.get(i.Opportunity__c);
                if (r != null) r.interviews++;
            }
            return rows.values();
        } catch (Exception e) {
            throw aura('Could not load the jobs: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static JobExtras getJobExtras(Id jobId) {
        try {
            JobExtras x = new JobExtras();
            Set<Id> ids = new Set<Id>{ jobId };
            for (Interview__c i : interviewsFor(ids, null, null)) x.interviews.add(personFromInterview(i));
            for (Presented_Candidate__c p : presentedFor(ids)) x.presented.add(personFromPresented(p));
            for (OpportunityContactRole r : [
                SELECT Id, Role, IsPrimary, ContactId, Contact.Name, Contact.Email, Contact.Phone
                FROM OpportunityContactRole WHERE OpportunityId = :jobId ORDER BY IsPrimary DESC, CreatedDate LIMIT 50
            ]) {
                Contact2 c = new Contact2();
                c.id = r.ContactId;
                c.name = r.Contact.Name;
                c.role = r.Role;
                c.primary = r.IsPrimary;
                c.email = r.Contact.Email;
                c.phone = r.Contact.Phone;
                x.contacts.add(c);
            }
            for (Task t : [
                SELECT Id, Subject, Status, ActivityDate, CreatedDate, Owner.Name, Description, TaskSubtype
                FROM Task WHERE WhatId = :jobId ORDER BY CreatedDate DESC LIMIT 40
            ]) {
                Activity a = new Activity();
                a.id = t.Id;
                a.kind = t.TaskSubtype == 'Call' ? 'Call' : (t.TaskSubtype == 'Email' ? 'Email' : 'Task');
                a.subject = t.Subject;
                a.status = t.Status;
                a.owner = t.Owner.Name;
                a.onDate = t.ActivityDate != null ? t.ActivityDate : t.CreatedDate.date();
                a.detail = shorten(t.Description, 200);
                x.activities.add(a);
            }
            for (Event e : [
                SELECT Id, Subject, StartDateTime, Owner.Name, Description
                FROM Event WHERE WhatId = :jobId ORDER BY StartDateTime DESC LIMIT 20
            ]) {
                Activity a = new Activity();
                a.id = e.Id;
                a.kind = 'Event';
                a.subject = e.Subject;
                a.owner = e.Owner.Name;
                a.onDate = e.StartDateTime == null ? null : e.StartDateTime.date();
                a.detail = shorten(e.Description, 200);
                x.activities.add(a);
            }
            Opportunity j = [SELECT Hold_Release_Reason__c FROM Opportunity WHERE Id = :jobId];
            x.holdLog = lines(j.Hold_Release_Reason__c);
            return x;
        } catch (Exception e) {
            throw aura('Could not load the job: ' + e.getMessage());
        }
    }

    /** One Presented_Candidate__c per person (skips people already presented for this job). Returns how many were created. */
    @AuraEnabled
    public static Integer presentCandidates(Id jobId, List<Id> candidateIds, String remark) {
        if (jobId == null || candidateIds == null || candidateIds.isEmpty()) throw aura('Choose at least one candidate.');
        try {
            Set<Id> already = new Set<Id>();
            for (Presented_Candidate__c p : [
                SELECT Candidate_Name__c FROM Presented_Candidate__c WHERE Opportunity__c = :jobId AND Candidate_Name__c IN :candidateIds
            ]) already.add(p.Candidate_Name__c);
            List<Presented_Candidate__c> rows = new List<Presented_Candidate__c>();
            for (Id c : candidateIds) {
                if (already.contains(c)) continue;
                rows.add(new Presented_Candidate__c(
                    Opportunity__c = jobId,
                    Candidate_Name__c = c,
                    Status__c = 'Presented',
                    Presented_To_Client__c = true,
                    Presented_Date__c = Date.today(),
                    Remark__c = String.isBlank(remark) ? null : remark
                ));
            }
            if (!rows.isEmpty()) insert rows;
            return rows.size();
        } catch (DmlException e) {
            throw aura(e.getDmlMessage(0));
        } catch (Exception e) {
            throw aura('Could not present the candidates: ' + e.getMessage());
        }
    }

    // ------------------------------------------------------------------ hold room, lineups, interviews

    @AuraEnabled
    public static List<JobRow> getHoldRoom(Boolean mine) {
        List<JobRow> out = new List<JobRow>();
        for (JobRow r : getJobs(mine)) if (r.onHold == true) out.add(r);
        return out;
    }

    @AuraEnabled
    public static List<PersonRow> getPresented(Boolean mine) {
        try {
            List<PersonRow> out = new List<PersonRow>();
            for (Presented_Candidate__c p : presentedFor(new Map<Id, Opportunity>(openJobs(mine)).keySet())) out.add(personFromPresented(p));
            return out;
        } catch (Exception e) {
            throw aura('Could not load the lineups: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static List<PersonRow> getInterviews(Boolean mine) {
        try {
            List<PersonRow> out = new List<PersonRow>();
            Datetime now = System.now();
            for (Interview__c i : interviewsFor(new Map<Id, Opportunity>(openJobs(mine)).keySet(), now.addDays(-30), now.addDays(60))) {
                out.add(personFromInterview(i));
            }
            return out;
        } catch (Exception e) {
            throw aura('Could not load the interviews: ' + e.getMessage());
        }
    }

    // ------------------------------------------------------------------ helpers

    static List<Opportunity> openJobs(Boolean mine) {
        Id me = UserInfo.getUserId();
        String q = 'SELECT Id, Name, Account.Name, StageName, Is_On_Hold__c, Hold_Release_Reason__c, Resource_Needed__c, '
            + 'Priority__c, CreatedDate, Owner.Name FROM Opportunity '
            + 'WHERE RecordType.DeveloperName = \'Resourcing\' AND IsClosed = false';
        if (mine == true) q += ' AND OwnerId = :me';
        q += ' ORDER BY CreatedDate DESC LIMIT 200';
        return Database.query(q);
    }

    static List<Job_Match__c> matches(Set<Id> jobIds) {
        return [
            SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity_Name__c, Opportunity_Name__r.Name,
                   Match_Score__c, Final_Score__c, LinkedIn_Match_Score__c, Score_Verdict__c
            FROM Job_Match__c
            WHERE Opportunity_Name__c IN :jobIds AND Match_Key__c != null
            ORDER BY Final_Score__c DESC NULLS LAST, Match_Score__c DESC NULLS LAST
            LIMIT 5000
        ];
    }

    static List<Presented_Candidate__c> presentedFor(Set<Id> jobIds) {
        return [
            SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity__c, Opportunity__r.Name, Status__c,
                   Presented_Date__c, Client_Interview_Date_Time__c, Remark__c, CreatedDate
            FROM Presented_Candidate__c
            WHERE Opportunity__c IN :jobIds
            ORDER BY CreatedDate DESC
            LIMIT 1000
        ];
    }

    static List<Interview__c> interviewsFor(Set<Id> jobIds, Datetime fromOn, Datetime toOn) {
        String q = 'SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity__c, Opportunity__r.Name, '
            + 'Interview_Stage__c, Interview_Round__c, Interview_Mode__c, Scheduled_Date_Time__c, Interviewer_Name__r.Name '
            + 'FROM Interview__c WHERE Opportunity__c IN :jobIds';
        if (fromOn != null) q += ' AND Scheduled_Date_Time__c >= :fromOn';
        if (toOn != null) q += ' AND Scheduled_Date_Time__c <= :toOn';
        q += ' ORDER BY Scheduled_Date_Time__c ASC NULLS LAST LIMIT 500';
        return Database.query(q);
    }

    static Set<String> presentedPairs(Set<Id> jobIds) {
        Set<String> out = new Set<String>();
        for (Presented_Candidate__c p : presentedFor(jobIds)) out.add(pair(p.Candidate_Name__c, p.Opportunity__c));
        return out;
    }

    static JobRow jobRow(Opportunity j) {
        JobRow r = new JobRow();
        r.id = j.Id;
        r.name = j.Name;
        r.client = j.Account?.Name;
        r.stage = j.StageName;
        r.onHold = j.Is_On_Hold__c == true;
        r.holdReason = r.onHold ? lastHold(j.Hold_Release_Reason__c) : null;
        r.priority = j.Priority__c;
        r.need = j.Resource_Needed__c == null ? 1 : j.Resource_Needed__c.intValue();
        r.owner = j.Owner?.Name;
        r.created = j.CreatedDate.date();
        r.ageDays = j.CreatedDate.date().daysBetween(Date.today());
        r.eligible = 0;
        r.strong = 0;
        r.presented = 0;
        r.interviews = 0;
        return r;
    }

    static PersonRow personFromMatch(Job_Match__c m) {
        PersonRow p = new PersonRow();
        p.id = m.Id;
        p.candidateId = m.Candidate_Name__c;
        p.candidateName = m.Candidate_Name__r?.Name;
        p.jobId = m.Opportunity_Name__c;
        p.jobName = m.Opportunity_Name__r?.Name;
        p.score = score(m);
        p.status = m.Score_Verdict__c;
        return p;
    }

    static PersonRow personFromPresented(Presented_Candidate__c x) {
        PersonRow p = new PersonRow();
        p.id = x.Id;
        p.candidateId = x.Candidate_Name__c;
        p.candidateName = x.Candidate_Name__r?.Name;
        p.jobId = x.Opportunity__c;
        p.jobName = x.Opportunity__r?.Name;
        p.status = x.Status__c;
        p.onDate = x.Presented_Date__c != null ? x.Presented_Date__c : x.CreatedDate.date();
        p.whenOn = x.Client_Interview_Date_Time__c;
        p.detail = shorten(x.Remark__c, 160);
        return p;
    }

    static PersonRow personFromInterview(Interview__c i) {
        PersonRow p = new PersonRow();
        p.id = i.Id;
        p.candidateId = i.Candidate_Name__c;
        p.candidateName = i.Candidate_Name__r?.Name;
        p.jobId = i.Opportunity__c;
        p.jobName = i.Opportunity__r?.Name;
        p.status = i.Interview_Stage__c;
        p.whenOn = i.Scheduled_Date_Time__c;
        List<String> bits = new List<String>();
        if (String.isNotBlank(i.Interview_Round__c)) bits.add(i.Interview_Round__c);
        if (String.isNotBlank(i.Interview_Mode__c)) bits.add(i.Interview_Mode__c);
        if (i.Interviewer_Name__r != null) bits.add(i.Interviewer_Name__r.Name);
        p.detail = String.join(bits, ' · ');
        return p;
    }

    static Decimal score(Job_Match__c m) {
        return m.Final_Score__c != null ? m.Final_Score__c : m.Match_Score__c;
    }

    static String pair(Id a, Id b) {
        return String.valueOf(a) + ':' + String.valueOf(b);
    }

    /** Latest "(Hold)" entry of the hold/release log written by the stage path, without the stage prefix. */
    @TestVisible
    static String lastHold(String log) {
        List<String> ls = lines(log);
        for (Integer i = ls.size() - 1; i >= 0; i--) {
            Integer at = ls[i].indexOf(HOLD_MARK);
            if (at >= 0) return ls[i].substring(at + HOLD_MARK.length()).removeStart(' - ').trim();
        }
        return ls.isEmpty() ? null : ls[ls.size() - 1];
    }

    static List<String> lines(String s) {
        List<String> out = new List<String>();
        if (String.isBlank(s)) return out;
        for (String l : s.split('\n')) if (String.isNotBlank(l)) out.add(l.trim());
        return out;
    }

    static String shorten(String s, Integer max) {
        if (s == null) return null;
        return s.length() > max ? s.left(max - 1) + '…' : s;
    }

    static AuraHandledException aura(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}
