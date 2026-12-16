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
        @AuraEnabled public List<JobBrief> jobs = new List<JobBrief>();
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
        @AuraEnabled public Integer newResumes = 0;
        @AuraEnabled public Integer newStrong = 0;
        @AuraEnabled public List<Attention> attention = new List<Attention>();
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
        // CM-360 (07-12-2026): the job's JD - JD_Lookup__c, else the latest Job_Description__c pointing at the job
        @AuraEnabled public Id jdId;
        @AuraEnabled public String jdName;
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
            Map<String, Bucket> buckets = new Map<String, Bucket>();
            for (String s : STAGES) {
                Bucket b = new Bucket(s, byStage.get(s));
                buckets.put(s, b);
                o.stages.add(b);
            }
            Map<Id, JobBrief> briefs = new Map<Id, JobBrief>();
            for (Opportunity j : jobs) {
                JobBrief b = new JobBrief();
                b.id = j.Id;
                b.name = j.Name;
                b.client = j.Account?.Name;
                b.ageDays = j.CreatedDate.date().daysBetween(Date.today());
                b.onHold = j.Is_On_Hold__c == true;
                briefs.put(j.Id, b);
                if (buckets.containsKey(j.StageName)) buckets.get(j.StageName).jobs.add(b);
            }
            Datetime weekAgo = System.now().addDays(-7);

            Set<Id> eligibleIds = new Set<Id>();
            Set<Id> strongIds = new Set<Id>();
            Set<Id> checked = new Set<Id>();
            Set<Id> toCheck = new Set<Id>();
            Set<Id> jobsWithStrong = new Set<Id>();
            Set<String> donePairs = presentedPairs(ids);
            for (Job_Match__c m : matches(ids)) {
                Decimal s = score(m);
                if (s == null || s < ELIGIBLE) continue;
                JobBrief jb = briefs.get(m.Opportunity_Name__c);
                if (jb != null) {
                    jb.eligible++;
                    if (jb.best == null || s > jb.best) jb.best = s;
                }
                if (s >= STRONG && m.CreatedDate >= weekAgo) o.newStrong++;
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
            for (Opportunity j : jobs) {
                String client = j.Account?.Name == null ? '' : ' · ' + j.Account.Name;
                if (!jobsWithStrong.contains(j.Id)) {
                    o.jobsWithoutStrong++;
                    if (j.Is_On_Hold__c != true) addAttention(o, 'nostrong', j.Name, 'No candidate at 70+ yet' + client, j.Id, 'matches');
                }
                if (j.CloseDate != null && j.CloseDate >= Date.today() && j.CloseDate <= Date.today().addDays(7)) {
                    addAttention(o, 'closing', j.Name, 'Closes ' + j.CloseDate.format() + client, j.Id, 'lineup');
                }
            }
            Date fiveDaysAgo = Date.today().addDays(-5);

            for (Presented_Candidate__c p : presentedFor(ids)) {
                o.presented++;
                if (p.Status__c == 'Presented') {
                    o.awaitingClient++;
                    if (o.waiting.size() < 6) o.waiting.add(personFromPresented(p));
                    Date presentedOn = p.Presented_Date__c != null ? p.Presented_Date__c : p.CreatedDate.date();
                    if (presentedOn <= fiveDaysAgo) {
                        addAttention(o, 'noreply', p.Candidate_Name__r?.Name,
                            'No client reply for ' + presentedOn.daysBetween(Date.today()) + ' days · ' + p.Opportunity__r?.Name, p.Opportunity__c, 'lineup');
                    }
                }
                if (p.Status__c == 'Selected' || p.Status__c == 'Joined') o.selected++;
            }
            Datetime now = System.now();
            for (Interview__c i : interviewsFor(ids, now.addDays(-1), now.addDays(7))) {
                o.interviewsWeek++;
                if (o.upcoming.size() < 6) o.upcoming.add(personFromInterview(i));
            }
            o.newResumes = [
                SELECT COUNT() FROM Account WHERE RecordType.DeveloperName = 'Candidates' AND CreatedDate = LAST_N_DAYS:7
            ];
            return o;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateMatchingController', 'getOverview');
            throw aura(CmErrors.friendly('Could not load the overview', e));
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
            UtilityClass.createElog(e, 'CandidateMatchingController', 'getJobs');
            throw aura(CmErrors.friendly('Could not load the jobs', e));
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
            Opportunity j = [SELECT Hold_Release_Reason__c, JD_Lookup__c, JD_Lookup__r.Name FROM Opportunity WHERE Id = :jobId];
            x.holdLog = lines(j.Hold_Release_Reason__c);
            if (j.JD_Lookup__c != null) {
                x.jdId = j.JD_Lookup__c;
                x.jdName = j.JD_Lookup__r.Name;
            } else {
                for (Job_Description__c jd : [
                    SELECT Id, Name FROM Job_Description__c WHERE Opportunity__c = :jobId ORDER BY CreatedDate DESC LIMIT 1
                ]) {
                    x.jdId = jd.Id;
                    x.jdName = jd.Name;
                }
            }
            return x;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateMatchingController', 'getJobExtras');
            throw aura(CmErrors.friendly('Could not load the job', e));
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
            UtilityClass.createElog(e, 'CandidateMatchingController', 'presentCandidates');
            throw aura(e.getDmlMessage(0));
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateMatchingController', 'presentCandidates');
            throw aura(CmErrors.friendly('Could not present the candidates', e));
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
            UtilityClass.createElog(e, 'CandidateMatchingController', 'getPresented');
            throw aura(CmErrors.friendly('Could not load the lineups', e));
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
            UtilityClass.createElog(e, 'CandidateMatchingController', 'getInterviews');
            throw aura(CmErrors.friendly('Could not load the interviews', e));
        }
    }

    // ------------------------------------------------------------------ shapes added 03-12-2026 (v21)

    /** One job in a stage bar's hover card. */
    public class JobBrief {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String client;
        @AuraEnabled public Decimal best;
        @AuraEnabled public Integer eligible = 0;
        @AuraEnabled public Integer ageDays;
        @AuraEnabled public Boolean onHold;
    }

    /** A "needs attention" line on the overview. */
    public class Attention {
        @AuraEnabled public String key;
        @AuraEnabled public String kind; // nostrong, closing, noreply
        @AuraEnabled public String title;
        @AuraEnabled public String sub;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String tab;
    }

    /** One line of the team feed: a Chatter post or a recruiting event. */
    public class FeedLine {
        @AuraEnabled public String key;
        @AuraEnabled public String kind; // post, presented, interview, match
        @AuraEnabled public String who;
        @AuraEnabled public String text;
        @AuraEnabled public String about;
        @AuraEnabled public Id jobId;
        @AuraEnabled public Id candidateId;
        @AuraEnabled public Datetime whenOn;
        @AuraEnabled public Integer comments;
    }

    /** A generic card line for the candidate 360. */
    public class Line {
        @AuraEnabled public String key;
        @AuraEnabled public Id id;
        @AuraEnabled public String title;
        @AuraEnabled public String sub;
        @AuraEnabled public String whenText;
        @AuraEnabled public String note;
        @AuraEnabled public String status;
        @AuraEnabled public List<String> tags = new List<String>();
        @AuraEnabled public Id jobId;
    }

    public class SkillLine {
        @AuraEnabled public String name;
        @AuraEnabled public String level;
        @AuraEnabled public String years;
        @AuraEnabled public Boolean primary;
        @AuraEnabled public Boolean certified;
    }

    public class MatchLine {
        @AuraEnabled public Id id;
        @AuraEnabled public Id jobId;
        @AuraEnabled public String jobName;
        @AuraEnabled public String client;
        @AuraEnabled public String stage;
        @AuraEnabled public Boolean openJob;
        @AuraEnabled public Decimal finalScore;
        @AuraEnabled public Decimal resumeScore;
        @AuraEnabled public Decimal linkedInScore;
        @AuraEnabled public String verdict;
        @AuraEnabled public List<String> matched = new List<String>();
        @AuraEnabled public List<String> missing = new List<String>();
        @AuraEnabled public String why;
        @AuraEnabled public Boolean presented = false;
    }

    public class Candidate360 {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public String initials;
        @AuraEnabled public String designation;
        @AuraEnabled public String organization;
        @AuraEnabled public String experience;
        @AuraEnabled public String location;
        @AuraEnabled public String preferredLocation;
        @AuraEnabled public String email;
        @AuraEnabled public String phone;
        @AuraEnabled public String linkedIn;
        @AuraEnabled public String notice;
        @AuraEnabled public String status;
        @AuraEnabled public String languages;
        @AuraEnabled public String headline;
        @AuraEnabled public String about;
        @AuraEnabled public String linkedInStatus;
        @AuraEnabled public Date linkedInOn;
        @AuraEnabled public Decimal bestScore;
        @AuraEnabled public List<MatchLine> matches = new List<MatchLine>();
        @AuraEnabled public List<Line> experienceLines = new List<Line>();
        @AuraEnabled public List<Line> education = new List<Line>();
        @AuraEnabled public List<SkillLine> skills = new List<SkillLine>();
        @AuraEnabled public List<String> linkedInSkills = new List<String>();
        @AuraEnabled public List<Line> certifications = new List<Line>();
        @AuraEnabled public List<Line> projects = new List<Line>();
        @AuraEnabled public List<Line> presented = new List<Line>();
        @AuraEnabled public List<Line> interviews = new List<Line>();
        @AuraEnabled public List<Line> files = new List<Line>();
        @AuraEnabled public List<Line> activity = new List<Line>();
    }

    // ------------------------------------------------------------------ team feed

    /** Chatter posts on the open jobs and their strong candidates, mixed with recent recruiting events. Newest first. */
    @AuraEnabled
    public static List<FeedLine> getFeed(Boolean mine) {
        try {
            List<Opportunity> jobs = openJobs(mine);
            Set<Id> jobIds = new Map<Id, Opportunity>(jobs).keySet();
            Set<Id> parents = new Set<Id>(jobIds);
            List<FeedLine> out = new List<FeedLine>();
            Datetime since = System.now().addDays(-14);
            Integer matchLines = 0;
            for (Job_Match__c m : matches(jobIds)) {
                Decimal s = score(m);
                if (s == null || s < STRONG) continue;
                parents.add(m.Candidate_Name__c);
                if (m.CreatedDate >= since && matchLines < 12) {
                    matchLines++;
                    FeedLine f = new FeedLine();
                    f.key = 'm' + m.Id;
                    f.kind = 'match';
                    f.who = 'Matching';
                    f.text = m.Candidate_Name__r?.Name + ' scored ' + s.round() + ' for ' + m.Opportunity_Name__r?.Name;
                    f.jobId = m.Opportunity_Name__c;
                    f.candidateId = m.Candidate_Name__c;
                    f.whenOn = m.CreatedDate;
                    out.add(f);
                }
            }
            for (FeedItem fi : [
                SELECT Id, Body, Title, CreatedDate, CreatedBy.Name, ParentId, Parent.Name, CommentCount
                FROM FeedItem WHERE ParentId IN :parents ORDER BY CreatedDate DESC LIMIT 25
            ]) {
                String body = fi.Body == null ? fi.Title : fi.Body.stripHtmlTags();
                if (String.isBlank(body)) continue;
                FeedLine f = new FeedLine();
                f.key = 'f' + fi.Id;
                f.kind = 'post';
                f.who = fi.CreatedBy?.Name;
                f.text = shorten(body, 400);
                f.about = fi.Parent?.Name;
                if (jobIds.contains(fi.ParentId)) {
                    f.jobId = fi.ParentId;
                } else {
                    f.candidateId = fi.ParentId;
                }
                f.whenOn = fi.CreatedDate;
                f.comments = fi.CommentCount;
                out.add(f);
            }
            for (Presented_Candidate__c p : presentedFor(jobIds)) {
                if (p.CreatedDate < since) continue;
                FeedLine f = new FeedLine();
                f.key = 'p' + p.Id;
                f.kind = 'presented';
                f.who = 'Lineup';
                f.text = p.Candidate_Name__r?.Name + ' · ' + (p.Status__c == null ? 'Presented' : p.Status__c) + ' · ' + p.Opportunity__r?.Name;
                f.jobId = p.Opportunity__c;
                f.candidateId = p.Candidate_Name__c;
                f.whenOn = p.CreatedDate;
                out.add(f);
            }
            for (Interview__c i : [
                SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity__c, Opportunity__r.Name,
                       Scheduled_Date_Time__c, CreatedDate, CreatedBy.Name
                FROM Interview__c WHERE Opportunity__c IN :jobIds AND CreatedDate >= :since ORDER BY CreatedDate DESC LIMIT 15
            ]) {
                FeedLine f = new FeedLine();
                f.key = 'i' + i.Id;
                f.kind = 'interview';
                f.who = i.CreatedBy?.Name;
                f.text = 'Interview booked: ' + i.Candidate_Name__r?.Name + ' for ' + i.Opportunity__r?.Name
                    + (i.Scheduled_Date_Time__c == null ? '' : ' on ' + i.Scheduled_Date_Time__c.format('dd MMM, h:mm a'));
                f.jobId = i.Opportunity__c;
                f.candidateId = i.Candidate_Name__c;
                f.whenOn = i.CreatedDate;
                out.add(f);
            }
            out.sort(new NewestFirst());
            while (out.size() > 30) out.remove(out.size() - 1);
            return out;
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateMatchingController', 'getFeed');
            throw aura(CmErrors.friendly('Could not load the feed', e));
        }
    }

    /** Posts a Chatter update on a job (or a candidate). */
    @AuraEnabled
    public static void postUpdate(Id parentId, String text) {
        if (parentId == null || String.isBlank(text)) throw aura('Choose a job and write something first.');
        try {
            insert new FeedItem(ParentId = parentId, Body = text.left(10000), Type = 'TextPost');
        } catch (DmlException e) {
            UtilityClass.createElog(e, 'CandidateMatchingController', 'postUpdate');
            throw aura(e.getDmlMessage(0));
        } catch (Exception e) {
            UtilityClass.createElog(e, 'CandidateMatchingController', 'postUpdate');
            throw aura(CmErrors.friendly('Could not post', e));
        }
    }

    class NewestFirst implements Comparator<FeedLine> {
        public Integer compare(FeedLine a, FeedLine b) {
            if (a.whenOn == b.whenOn) return 0;
            if (a.whenOn == null) return 1;
            if (b.whenOn == null) return -1;
            return a.whenOn > b.whenOn ? -1 : 1;
        }
    }

    // ------------------------------------------------------------------ candidate 360

    /** Everything about one candidate for the 360 popup. Each card loads on its own, so one problem never blanks the rest. */
    /**
     * CM-TC-018 (09-12-2026): about how many Einstein calls a Re-score of this job will make, shown before it runs.
     * Same queue as JobMatchJob (JobMatchEngine.jobQueue, limits from Match Setting), minus those whose AI input did not
     * change since their last AI answer. A job nobody was scored for yet counts as up to the per-job limit. Read only.
     */
    @AuraEnabled
    public static Integer estimateRescoreCalls(Id jobId) {
        if (jobId == null) return 0;
        List<Opportunity> jobs = JobMatchEngine.queryJobs(new Set<Id>{ jobId }, false);
        if (jobs.isEmpty()) return 0;
        Integer scored = [SELECT COUNT() FROM Job_Match__c WHERE Opportunity_Name__c = :jobId AND Match_Key__c != null];
        if (scored == 0) return JobMatchEngine.settings().topPerJob;
        String jobText = JobMatchEngine.jobText(JobMatchEngine.jobProfile(jobs[0]));
        // Fix 15 (09-12-2026): the same queue the re-score builds (JobMatchEngine.jobQueue), so estimate and run agree.
        // Before, ties were sorted by Scored_On__c, which the re-score itself changes, so a different person could make the top list.
        Set<Id> queued = new Map<Id, Job_Match__c>(JobMatchEngine.jobQueue(new Set<Id>{ jobId })).keySet();
        List<Job_Match__c> top = [
            SELECT Candidate_Name__c, AI_Fit_Score__c, AI_Input_Hash__c FROM Job_Match__c WHERE Id IN :queued
        ];
        Set<Id> people = new Set<Id>();
        for (Job_Match__c m : top) people.add(m.Candidate_Name__c);
        Map<Id, String> personText = new Map<Id, String>();
        for (Account a : JobMatchEngine.queryPeople(people)) {
            personText.put(a.Id, JobMatchEngine.personText(JobMatchEngine.personProfile(a)));
        }
        Integer calls = 0;
        for (Job_Match__c m : top) {
            String p = personText.get(m.Candidate_Name__c);
            if (p == null) continue; // JobMatchJob.aiScore skips these too (person no longer in the pool)
            if (m.AI_Fit_Score__c == null || m.AI_Input_Hash__c != JobMatchEngine.fingerprint(jobText, p)) calls++;
        }
        return calls;
    }

    @AuraEnabled
    public static Candidate360 getCandidate360(Id candidateId) {
        if (candidateId == null) throw aura('No candidate was given.');
        List<Account> accs = [
            SELECT Id, Name, Designation__c, Current_Organization__c, Experience_Years__c, Years_of_Experience__c, Current_Location__c,
                   Preferred_location__c, Personal_Email__c, Phone, LinkedIn__c, Notice_Period__c, Status__c, Languages_Known__c,
                   Description, LinkedIn_Headline__c, LinkedIn_About__c, LinkedIn_Status__c, LinkedIn_Captured_On__c,
                   Past_Companies__c, Work_Experience__c, LinkedIn_Experience__c, Degree__c, College_Name__c, Qualification__c,
                   LinkedIn_Education__c, LinkedIn_Skills__c
            FROM Account WHERE Id = :candidateId
        ];
        if (accs.isEmpty()) throw aura('This candidate was not found, or you do not have access to it.');
        Account a = accs[0];
        Candidate360 c = new Candidate360();
        c.id = a.Id;
        c.name = a.Name;
        c.initials = initials(a.Name);
        c.designation = a.Designation__c;
        c.organization = a.Current_Organization__c;
        c.experience = a.Experience_Years__c != null ? a.Experience_Years__c.stripTrailingZeros().toPlainString() + ' years' : a.Years_of_Experience__c;
        c.location = a.Current_Location__c;
        c.preferredLocation = a.Preferred_location__c;
        c.email = a.Personal_Email__c;
        c.phone = a.Phone;
        c.linkedIn = a.LinkedIn__c;
        c.notice = a.Notice_Period__c;
        c.status = a.Status__c == null ? null : String.valueOf(a.Status__c);
        c.languages = a.Languages_Known__c;
        c.headline = a.LinkedIn_Headline__c;
        c.about = shorten(String.isNotBlank(a.LinkedIn_About__c) ? a.LinkedIn_About__c : a.Description, 900);
        c.linkedInStatus = a.LinkedIn_Status__c == null ? null : String.valueOf(a.LinkedIn_Status__c);
        c.linkedInOn = a.LinkedIn_Captured_On__c == null ? null : Date.valueOf(a.LinkedIn_Captured_On__c);

        try { loadMatches(c); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'matches'); }
        try { loadExperience(c, a); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'experience'); }
        try { loadEducation(c, a); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'education'); }
        try { loadSkills(c, a); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'skills'); }
        try { loadCertifications(c); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'certifications'); }
        try { loadProjects(c); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'projects'); }
        try { loadPipeline(c); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'pipeline'); }
        try { loadFilesAndActivity(c); } catch (Exception e) { UtilityClass.createElog(e, 'CandidateMatchingController', 'getCandidate360'); log(e, 'files'); }
        return c;
    }

    static void loadMatches(Candidate360 c) {
        Set<Id> presentedJobs = new Set<Id>();
        for (Presented_Candidate__c p : [SELECT Opportunity__c FROM Presented_Candidate__c WHERE Candidate_Name__c = :c.id LIMIT 500]) {
            presentedJobs.add(p.Opportunity__c);
        }
        for (Job_Match__c m : [
            SELECT Id, Opportunity_Name__c, Opportunity_Name__r.Name, Opportunity_Name__r.Account.Name, Opportunity_Name__r.StageName,
                   Opportunity_Name__r.IsClosed, Match_Score__c, Final_Score__c, LinkedIn_Match_Score__c, Score_Verdict__c,
                   Skills_Matched__c, Skills_Missing__c, Explanation__c, Verdict_Reasons__c
            FROM Job_Match__c WHERE Candidate_Name__c = :c.id AND Match_Key__c != null
            ORDER BY Final_Score__c DESC NULLS LAST, Match_Score__c DESC NULLS LAST LIMIT 30
        ]) {
            MatchLine l = new MatchLine();
            l.id = m.Id;
            l.jobId = m.Opportunity_Name__c;
            l.jobName = m.Opportunity_Name__r?.Name;
            l.client = m.Opportunity_Name__r?.Account?.Name;
            l.stage = m.Opportunity_Name__r?.StageName;
            l.openJob = m.Opportunity_Name__r != null && m.Opportunity_Name__r.IsClosed == false;
            l.finalScore = score(m);
            l.resumeScore = m.Match_Score__c;
            l.linkedInScore = m.LinkedIn_Match_Score__c;
            l.verdict = m.Score_Verdict__c == null ? null : String.valueOf(m.Score_Verdict__c);
            l.matched = splitList(m.Skills_Matched__c, 12);
            l.missing = splitList(m.Skills_Missing__c, 8);
            l.why = shorten(String.isNotBlank(m.Verdict_Reasons__c) ? m.Verdict_Reasons__c : m.Explanation__c, 400);
            l.presented = presentedJobs.contains(m.Opportunity_Name__c);
            c.matches.add(l);
            if (l.finalScore != null && (c.bestScore == null || l.finalScore > c.bestScore)) c.bestScore = l.finalScore;
        }
    }

    /** "Company (2021-07 to 2023-05) Title, Company (...) Title" as written by the resume reader. */
    @TestVisible
    static List<Line> parseCompanies(String text) {
        List<Line> out = new List<Line>();
        if (String.isBlank(text)) return out;
        Matcher mt = Pattern.compile('([^,(]+?)\\s*\\(([^)]*)\\)\\s*([^,]*)').matcher(text);
        Integer i = 0;
        while (mt.find() && out.size() < 15) {
            Line l = new Line();
            l.key = 'x' + (i++);
            l.title = mt.group(3).trim();
            l.sub = mt.group(1).trim();
            l.whenText = mt.group(2).trim();
            if (String.isBlank(l.title)) {
                l.title = l.sub;
                l.sub = null;
            }
            out.add(l);
        }
        if (out.isEmpty()) {
            for (String part : text.split('[\\n;]')) {
                if (String.isBlank(part) || out.size() >= 15) continue;
                Line l = new Line();
                l.key = 'x' + (i++);
                l.title = part.trim();
                out.add(l);
            }
        }
        return out;
    }

    static void loadExperience(Candidate360 c, Account a) {
        if (String.isNotBlank(a.Current_Organization__c) || String.isNotBlank(a.Designation__c)) {
            Line cur = new Line();
            cur.key = 'now';
            cur.title = String.isBlank(a.Designation__c) ? 'Current role' : a.Designation__c;
            cur.sub = a.Current_Organization__c;
            cur.whenText = 'Current';
            cur.status = 'current';
            c.experienceLines.add(cur);
        }
        List<Line> past = parseCompanies(a.Past_Companies__c);
        if (past.isEmpty()) past = parseCompanies(a.Work_Experience__c);
        c.experienceLines.addAll(past);
        if (String.isNotBlank(a.LinkedIn_Experience__c)) {
            Line li = new Line();
            li.key = 'li';
            li.title = 'From LinkedIn';
            li.note = shorten(a.LinkedIn_Experience__c, 1200);
            li.status = 'linkedin';
            c.experienceLines.add(li);
        }
    }

    static void loadEducation(Candidate360 c, Account a) {
        if (String.isNotBlank(a.Degree__c) || String.isNotBlank(a.College_Name__c) || String.isNotBlank(a.Qualification__c)) {
            Line l = new Line();
            l.key = 'ed';
            l.title = String.isNotBlank(a.Degree__c) ? a.Degree__c : (String.isNotBlank(a.Qualification__c) ? a.Qualification__c : 'Education');
            l.sub = a.College_Name__c;
            if (String.isNotBlank(a.Degree__c) && String.isNotBlank(a.Qualification__c) && a.Qualification__c != a.Degree__c) l.note = a.Qualification__c;
            c.education.add(l);
        }
        if (String.isNotBlank(a.LinkedIn_Education__c)) {
            Line l = new Line();
            l.key = 'edli';
            l.title = 'From LinkedIn';
            l.note = shorten(a.LinkedIn_Education__c, 800);
            l.status = 'linkedin';
            c.education.add(l);
        }
    }

    static void loadSkills(Candidate360 c, Account a) {
        for (Employee_Skill__c s : [
            SELECT Name, Skill_Name__c, Proficiency__c, Years_of_Experience__c, Primary_Secondary_Skill__c, Is_Skill_Certified__c
            FROM Employee_Skill__c WHERE Employee_Name__c = :c.id ORDER BY Name LIMIT 80
        ]) {
            SkillLine l = new SkillLine();
            l.name = String.isNotBlank(s.Skill_Name__c) ? s.Skill_Name__c : s.Name;
            l.level = s.Proficiency__c == null ? null : String.valueOf(s.Proficiency__c);
            l.years = s.Years_of_Experience__c;
            l.primary = s.Primary_Secondary_Skill__c != null && String.valueOf(s.Primary_Secondary_Skill__c).startsWithIgnoreCase('primary');
            l.certified = s.Is_Skill_Certified__c == true;
            c.skills.add(l);
        }
        c.linkedInSkills = splitList(a.LinkedIn_Skills__c, 30);
    }

    static void loadCertifications(Candidate360 c) {
        for (Certification__c x : [
            SELECT Id, Name, Full_Certification_Name__c, Issuing_Organization__c, Issue_Date__c, Expiration_Date__c, Status__c
            FROM Certification__c WHERE Candidate_Name__c = :c.id ORDER BY Issue_Date__c DESC NULLS LAST LIMIT 40
        ]) {
            Line l = new Line();
            l.key = x.Id;
            l.id = x.Id;
            l.title = String.isNotBlank(x.Full_Certification_Name__c) ? x.Full_Certification_Name__c : x.Name;
            l.sub = x.Issuing_Organization__c == null ? null : String.valueOf(x.Issuing_Organization__c);
            List<String> w = new List<String>();
            if (x.Issue_Date__c != null) w.add('Issued ' + x.Issue_Date__c.format());
            if (x.Expiration_Date__c != null) w.add('expires ' + x.Expiration_Date__c.format());
            l.whenText = String.join(w, ' · ');
            l.status = x.Status__c == null ? null : String.valueOf(x.Status__c);
            c.certifications.add(l);
        }
    }

    static void loadProjects(Candidate360 c) {
        for (Project_Experience__c x : [
            SELECT Id, Name, Project_Name__c, Full_Project_Name__c, Client_Name__c, Project_Role__c, Designation_Job_Title__c,
                   Start_Date__c, End_Date__c, Skills_Applied__c, Tools_Used__c, Responsibilities__c, Achievements__c
            FROM Project_Experience__c WHERE Employee_Name__c = :c.id ORDER BY Start_Date__c DESC NULLS LAST LIMIT 30
        ]) {
            Line l = new Line();
            l.key = x.Id;
            l.id = x.Id;
            String pname = x.Project_Name__c == null ? null : String.valueOf(x.Project_Name__c);
            String fname = x.Full_Project_Name__c == null ? null : String.valueOf(x.Full_Project_Name__c);
            l.title = String.isNotBlank(pname) ? pname : (String.isNotBlank(fname) ? fname : x.Name);
            List<String> sub = new List<String>();
            if (x.Client_Name__c != null) sub.add(String.valueOf(x.Client_Name__c));
            String role = x.Project_Role__c != null ? String.valueOf(x.Project_Role__c) : (x.Designation_Job_Title__c == null ? null : String.valueOf(x.Designation_Job_Title__c));
            if (String.isNotBlank(role)) sub.add(role);
            l.sub = String.join(sub, ' · ');
            if (x.Start_Date__c != null || x.End_Date__c != null) {
                l.whenText = (x.Start_Date__c == null ? '' : x.Start_Date__c.format()) + ' – ' + (x.End_Date__c == null ? 'now' : x.End_Date__c.format());
            }
            String resp = x.Responsibilities__c == null ? null : String.valueOf(x.Responsibilities__c);
            String ach = x.Achievements__c == null ? null : String.valueOf(x.Achievements__c);
            l.note = shorten(String.isNotBlank(resp) ? resp : ach, 300);
            String sk = x.Skills_Applied__c == null ? null : String.valueOf(x.Skills_Applied__c);
            String tools = x.Tools_Used__c == null ? null : String.valueOf(x.Tools_Used__c);
            l.tags = splitList(String.isNotBlank(sk) ? sk : tools, 10);
            c.projects.add(l);
        }
    }

    static void loadPipeline(Candidate360 c) {
        for (Presented_Candidate__c p : [
            SELECT Id, Opportunity__c, Opportunity__r.Name, Status__c, Presented_Date__c, CreatedDate, Client_Interview_Date_Time__c,
                   Client_Interview_Result__c, Remark__c
            FROM Presented_Candidate__c WHERE Candidate_Name__c = :c.id ORDER BY CreatedDate DESC LIMIT 30
        ]) {
            Line l = new Line();
            l.key = p.Id;
            l.id = p.Id;
            l.jobId = p.Opportunity__c;
            l.title = p.Opportunity__r?.Name;
            l.status = p.Status__c;
            Date presentedOn = p.Presented_Date__c != null ? p.Presented_Date__c : p.CreatedDate.date();
            l.whenText = 'Presented ' + presentedOn.format();
            List<String> sub = new List<String>();
            if (p.Client_Interview_Date_Time__c != null) sub.add('Client interview ' + p.Client_Interview_Date_Time__c.format('dd MMM, h:mm a'));
            if (p.Client_Interview_Result__c != null) sub.add(String.valueOf(p.Client_Interview_Result__c));
            l.sub = String.join(sub, ' · ');
            l.note = shorten(p.Remark__c, 200);
            c.presented.add(l);
        }
        for (Interview__c i : [
            SELECT Id, Opportunity__c, Opportunity__r.Name, Interview_Round__c, Interview_Mode__c, Interview_Stage__c,
                   Scheduled_Date_Time__c, Rating__c, Notes__c, Interviewer_Name__r.Name
            FROM Interview__c WHERE Candidate_Name__c = :c.id ORDER BY Scheduled_Date_Time__c DESC NULLS LAST LIMIT 30
        ]) {
            Line l = new Line();
            l.key = i.Id;
            l.id = i.Id;
            l.jobId = i.Opportunity__c;
            l.title = i.Opportunity__r?.Name;
            l.status = i.Interview_Stage__c == null ? null : String.valueOf(i.Interview_Stage__c);
            l.whenText = i.Scheduled_Date_Time__c == null ? 'Not scheduled' : i.Scheduled_Date_Time__c.format('dd MMM yyyy, h:mm a');
            List<String> sub = new List<String>();
            if (i.Interview_Round__c != null) sub.add(String.valueOf(i.Interview_Round__c));
            if (i.Interview_Mode__c != null) sub.add(String.valueOf(i.Interview_Mode__c));
            if (i.Interviewer_Name__r != null) sub.add(i.Interviewer_Name__r.Name);
            if (i.Rating__c != null) sub.add('Rating ' + String.valueOf(i.Rating__c));
            l.sub = String.join(sub, ' · ');
            l.note = shorten(i.Notes__c == null ? null : String.valueOf(i.Notes__c), 200);
            c.interviews.add(l);
        }
    }

    static void loadFilesAndActivity(Candidate360 c) {
        for (ContentDocumentLink l : [
            SELECT ContentDocumentId, ContentDocument.Title, ContentDocument.FileExtension, ContentDocument.CreatedDate
            FROM ContentDocumentLink WHERE LinkedEntityId = :c.id ORDER BY ContentDocument.CreatedDate DESC LIMIT 20
        ]) {
            Line f = new Line();
            f.key = l.ContentDocumentId;
            f.id = l.ContentDocumentId;
            f.title = l.ContentDocument.Title;
            f.sub = l.ContentDocument.FileExtension == null ? null : l.ContentDocument.FileExtension.toUpperCase();
            f.whenText = l.ContentDocument.CreatedDate.format('dd MMM yyyy');
            c.files.add(f);
        }
        for (Task t : [
            SELECT Id, Subject, CreatedDate, Owner.Name, TaskSubtype, Description FROM Task WHERE WhatId = :c.id ORDER BY CreatedDate DESC LIMIT 15
        ]) {
            Line l = new Line();
            l.key = t.Id;
            l.id = t.Id;
            l.title = t.Subject;
            l.sub = (t.TaskSubtype == 'Call' ? 'Call' : (t.TaskSubtype == 'Email' ? 'Email' : 'Task')) + ' · ' + t.Owner.Name;
            l.whenText = t.CreatedDate.format('dd MMM yyyy');
            l.note = shorten(t.Description, 160);
            c.activity.add(l);
        }
        for (FeedItem fi : [
            SELECT Id, Body, Title, CreatedDate, CreatedBy.Name FROM FeedItem WHERE ParentId = :c.id ORDER BY CreatedDate DESC LIMIT 15
        ]) {
            String body = fi.Body == null ? fi.Title : fi.Body.stripHtmlTags();
            if (String.isBlank(body)) continue;
            Line l = new Line();
            l.key = fi.Id;
            l.id = fi.Id;
            l.title = shorten(body, 200);
            l.sub = 'Chatter · ' + fi.CreatedBy?.Name;
            l.whenText = fi.CreatedDate.format('dd MMM yyyy');
            c.activity.add(l);
        }
    }

    @TestVisible
    static List<String> splitList(String s, Integer max) {
        List<String> out = new List<String>();
        if (String.isBlank(s)) return out;
        Set<String> seen = new Set<String>();
        for (String part : s.split('[,;\\n|]')) {
            String t = part.trim().removeStart('-').removeStart('•').trim();
            if (String.isBlank(t) || t.length() > 60 || seen.contains(t.toLowerCase())) continue;
            seen.add(t.toLowerCase());
            out.add(t);
            if (out.size() >= max) break;
        }
        return out;
    }

    static String initials(String name) {
        if (String.isBlank(name)) return '?';
        List<String> parts = name.trim().split('\\s+');
        String out = parts[0].left(1);
        if (parts.size() > 1) out += parts[parts.size() - 1].left(1);
        return out.toUpperCase();
    }

    static void addAttention(Overview o, String kind, String title, String sub, Id jobId, String tab) {
        if (o.attention.size() >= 8) return;
        Attention a = new Attention();
        a.key = kind + o.attention.size();
        a.kind = kind;
        a.title = title;
        a.sub = sub;
        a.jobId = jobId;
        a.tab = tab;
        o.attention.add(a);
    }

    static void log(Exception e, String what) {
        System.debug(LoggingLevel.WARN, 'Candidate 360 ' + what + ': ' + e.getMessage());
    }

    // ------------------------------------------------------------------ helpers

    static List<Opportunity> openJobs(Boolean mine) {
        Id me = UserInfo.getUserId();
        String q = 'SELECT Id, Name, Account.Name, StageName, Is_On_Hold__c, Hold_Release_Reason__c, Resource_Needed__c, '
            + 'Priority__c, CreatedDate, CloseDate, Owner.Name FROM Opportunity '
            + 'WHERE RecordType.DeveloperName = \'Resourcing\' AND IsClosed = false';
        if (mine == true) q += ' AND OwnerId = :me';
        q += ' ORDER BY CreatedDate DESC LIMIT 200';
        return Database.query(q);
    }

    static List<Job_Match__c> matches(Set<Id> jobIds) {
        return [
            SELECT Id, Candidate_Name__c, Candidate_Name__r.Name, Opportunity_Name__c, Opportunity_Name__r.Name,
                   Match_Score__c, Final_Score__c, LinkedIn_Match_Score__c, Score_Verdict__c, CreatedDate
            FROM Job_Match__c
            WHERE Opportunity_Name__c IN :jobIds AND Match_Key__c != null AND Candidate_Name__c != null // CM-TC-016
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