@isTest
private class CandidateMatchingControllerTest {

    @testSetup
    static void setup() {
        Account client = new Account(Name = 'Client Co', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        insert client;
        Account cand = LinkedInFetchControllerTest.candidate(true);
        Account cand2 = new Account(Name = 'Priya Sharma', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Candidates'),
            Designation__c = 'QA Engineer', Years_of_Experience__c = '4 years');
        insert cand2;
        Opportunity job = new Opportunity(Name = 'Salesforce Developer', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30),
            Skills_Required__c = 'Apex, LWC, SOQL', Experience_Required__c = '3-8 years', Job_Location__c = 'Chennai',
            Role_Required__c = 'Salesforce Developer', Job_Description__c = 'Salesforce developer for Apex and LWC.',
            Generate_Match__c = 'Ignore', Resource_Needed__c = 2);
        Opportunity held = new Opportunity(Name = 'Java Developer', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Qualified', CloseDate = Date.today().addDays(30),
            Skills_Required__c = 'Java', Experience_Required__c = '5 years', Job_Location__c = 'Pune',
            Role_Required__c = 'Java Developer', Job_Description__c = 'Java developer.', Generate_Match__c = 'Ignore',
            Is_On_Hold__c = true, Hold_Release_Reason__c = 'Discovery (Hold) - Old reason\nDiscovery (Release) - Back on\nQualified (Hold) - Client budget freeze');
        insert new List<Opportunity>{ job, held };
        insert new List<Job_Match__c>{
            new Job_Match__c(Candidate_Name__c = cand.Id, Opportunity_Name__c = job.Id, Match_Score__c = 92, Quick_Fit_Score__c = 92,
                LinkedIn_Match_Score__c = 25, Verified_Score__c = 25, Score_Verdict__c = 'Mismatch',
                LinkedIn_Scored_On__c = Datetime.now(), Match_Status__c = 'AI Scored', Match_Key__c = JobMatchEngine.key(job.Id, cand.Id)),
            new Job_Match__c(Candidate_Name__c = cand2.Id, Opportunity_Name__c = job.Id, Match_Score__c = 78, Quick_Fit_Score__c = 78,
                Match_Status__c = 'AI Scored', Match_Key__c = JobMatchEngine.key(job.Id, cand2.Id))
        };
        Account panel = new Account(Name = 'Panel Person');
        insert panel;
        insert new Interview__c(Candidate_Name__c = cand2.Id, Opportunity__c = job.Id, Interviewer_Name__c = panel.Id,
            Interview_Round__c = 'Technical Round 1', Interview_Mode__c = 'Online', Scheduled_Date_Time__c = Datetime.now().addDays(2));
        Contact c = new Contact(LastName = 'Manager', AccountId = client.Id, Email = 'manager@example.com');
        insert c;
        insert new OpportunityContactRole(OpportunityId = job.Id, ContactId = c.Id, Role = 'Decision Maker', IsPrimary = true);
        insert new Task(WhatId = job.Id, Subject = 'Call with client', Status = 'Completed', TaskSubtype = 'Call', Description = 'Wants two developers');
        insert new Event(WhatId = job.Id, Subject = 'Kick-off', StartDateTime = Datetime.now().addDays(1), EndDateTime = Datetime.now().addDays(1).addHours(1));
    }

    static Opportunity job() { return [SELECT Id FROM Opportunity WHERE Name = 'Salesforce Developer' LIMIT 1]; }
    static Account priya() { return [SELECT Id FROM Account WHERE Name = 'Priya Sharma' LIMIT 1]; }

    @isTest
    static void overviewCountsJobsPeopleAndHolds() {
        CandidateMatchingController.Overview o = CandidateMatchingController.getOverview(false);
        System.assertEquals(2, o.openJobs);
        System.assertEquals(1, o.onHold);
        System.assertEquals(3, o.positions, '2 + 1 (blank counts as 1)');
        System.assertEquals(8, o.stages.size());
        System.assertEquals(1, o.interviewsWeek);
        System.assert(o.eligiblePeople >= 1, 'Priya is eligible');
        System.assert(o.linkedInToCheck >= 1, 'Priya has no LinkedIn score');
        System.assertEquals(0, o.presented);
        System.assertNotEquals(null, CandidateMatchingController.getOverview(true), 'mine works too');
    }

    @isTest
    static void jobsCarryCountsAndHoldReason() {
        List<CandidateMatchingController.JobRow> rows = CandidateMatchingController.getJobs(false);
        System.assertEquals(2, rows.size());
        for (CandidateMatchingController.JobRow r : rows) {
            if (r.name == 'Java Developer') {
                System.assertEquals(true, r.onHold);
                System.assertEquals('Client budget freeze', r.holdReason, 'latest (Hold) entry wins');
            } else {
                System.assertEquals(2, r.need);
                System.assertEquals(1, r.interviews);
                System.assert(r.eligible >= 1);
            }
        }
        List<CandidateMatchingController.JobRow> held = CandidateMatchingController.getHoldRoom(false);
        System.assertEquals(1, held.size());
        System.assertEquals('Java Developer', held[0].name);
    }

    @isTest
    static void jobExtrasListEverythingOnTheJob() {
        CandidateMatchingController.JobExtras x = CandidateMatchingController.getJobExtras(job().Id);
        System.assertEquals(1, x.interviews.size());
        System.assertEquals('Priya Sharma', x.interviews[0].candidateName);
        System.assertEquals(1, x.contacts.size());
        System.assertEquals('Decision Maker', x.contacts[0].role);
        System.assertEquals(2, x.activities.size(), 'one task and one event');
        System.assertEquals(0, x.holdLog.size());
        System.assertEquals(1, CandidateMatchingController.getInterviews(false).size());
        System.assertEquals(null, x.jdId, 'no JD yet');
    }

    @isTest
    static void jobExtrasFindTheJobDescription() {
        Id jobId = job().Id;
        Job_Description__c jd = new Job_Description__c(Opportunity__c = jobId, Job_Tagline__c = 'Salesforce Developer');
        insert jd;
        CandidateMatchingController.JobExtras x = CandidateMatchingController.getJobExtras(jobId);
        System.assertEquals(jd.Id, x.jdId, 'JD pointing at the job');
        update new Opportunity(Id = jobId, JD_Lookup__c = jd.Id);
        x = CandidateMatchingController.getJobExtras(jobId);
        System.assertEquals(jd.Id, x.jdId, 'JD lookup on the job');
        System.assertNotEquals(null, x.jdName);
    }

    @isTest
    static void presentingCreatesOneRecordPerPersonOnce() {
        Id jobId = job().Id;
        Id p = priya().Id;
        Test.startTest();
        System.assertEquals(1, CandidateMatchingController.presentCandidates(jobId, new List<Id>{ p }, 'Strong QA profile'));
        System.assertEquals(0, CandidateMatchingController.presentCandidates(jobId, new List<Id>{ p }, null), 'already presented');
        Test.stopTest();
        Presented_Candidate__c pc = [SELECT Status__c, Presented_To_Client__c, Remark__c FROM Presented_Candidate__c WHERE Opportunity__c = :jobId];
        System.assertEquals('Presented', pc.Status__c);
        System.assertEquals(true, pc.Presented_To_Client__c);
        System.assertEquals('Strong QA profile', pc.Remark__c);
        System.assertEquals(1, CandidateMatchingController.getPresented(false).size());
        System.assertEquals(1, CandidateMatchingController.getOverview(false).presented);
    }

    @isTest
    static void presentingNobodyIsRefused() {
        try {
            CandidateMatchingController.presentCandidates(job().Id, new List<Id>(), null);
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('at least one'));
        }
    }

    @isTest
    static void overviewStageBarsCarryTheirJobs() {
        CandidateMatchingController.Overview o = CandidateMatchingController.getOverview(false);
        Boolean found = false;
        for (CandidateMatchingController.Bucket b : o.stages) {
            if (b.label == 'Discovery') {
                System.assertEquals(1, b.jobs.size());
                System.assertEquals('Salesforce Developer', b.jobs[0].name);
                System.assertEquals(78, b.jobs[0].best, 'the LinkedIn mismatch pulls the 92 below 50, so Priya is best');
                found = true;
            }
        }
        System.assert(found, 'Discovery bar is there');
        System.assert(o.newStrong >= 1, 'both matches were created today');
        System.assert(o.newResumes >= 2, 'two candidates created today');
    }

    @isTest
    static void feedMixesEventsAndPosts() {
        Id jobId = job().Id;
        insert new Presented_Candidate__c(Opportunity__c = jobId, Candidate_Name__c = priya().Id, Status__c = 'Presented');
        Test.startTest();
        try {
            CandidateMatchingController.postUpdate(jobId, 'Client wants profiles by Friday');
        } catch (AuraHandledException e) {
            System.debug('Chatter not available on this object: ' + e.getMessage());
        }
        List<CandidateMatchingController.FeedLine> feed = CandidateMatchingController.getFeed(false);
        Test.stopTest();
        Set<String> kinds = new Set<String>();
        for (CandidateMatchingController.FeedLine f : feed) kinds.add(f.kind);
        System.assert(kinds.contains('match'), 'new strong matches show');
        System.assert(kinds.contains('presented'), 'the lineup shows');
        System.assert(kinds.contains('interview'), 'the interview shows');
        try {
            CandidateMatchingController.postUpdate(null, ' ');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Choose a job'));
        }
    }

    @isTest
    static void candidate360ShowsEverything() {
        Account p = priya();
        update new Account(Id = p.Id, Past_Companies__c = 'Acme (2019-01 to 2021-06) QA Engineer, Beta Labs (2021-07 to 2024-01) Senior QA',
            Degree__c = 'B.E.', College_Name__c = 'Anna University', Current_Organization__c = 'Gamma');
        insert new Certification__c(Name = 'ISTQB', Candidate_Name__c = p.Id, Issue_Date__c = Date.today().addYears(-1));
        insert new Presented_Candidate__c(Opportunity__c = job().Id, Candidate_Name__c = p.Id, Status__c = 'Presented', Remark__c = 'Good');
        Test.startTest();
        CandidateMatchingController.Candidate360 c = CandidateMatchingController.getCandidate360(p.Id);
        Test.stopTest();
        System.assertEquals('Priya Sharma', c.name);
        System.assertEquals('PS', c.initials);
        System.assertEquals(1, c.matches.size());
        System.assertEquals(78, c.bestScore);
        System.assertEquals(true, c.matches[0].presented);
        System.assertEquals(3, c.experienceLines.size(), 'current job + two past jobs');
        System.assertEquals('Senior QA', c.experienceLines[2].title);
        System.assertEquals('Beta Labs', c.experienceLines[2].sub);
        System.assertEquals(1, c.education.size());
        System.assertEquals(1, c.certifications.size());
        System.assertEquals(1, c.presented.size());
        System.assertEquals(1, c.interviews.size());
        try {
            CandidateMatchingController.getCandidate360(null);
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('No candidate'));
        }
    }

    @isTest
    static void textHelpers() {
        System.assertEquals(1, CandidateMatchingController.parseCompanies('Worked at a few places').size(), 'plain text is kept as one line');
        System.assertEquals(0, CandidateMatchingController.parseCompanies(null).size());
        System.assertEquals(new List<String>{ 'Apex', 'LWC' }, CandidateMatchingController.splitList('Apex, LWC; apex', 5));
    }

    @isTest
    static void holdLogParsing() {
        System.assertEquals(null, CandidateMatchingController.lastHold(null));
        System.assertEquals('Plain note', CandidateMatchingController.lastHold('Plain note'));
        System.assertEquals('B', CandidateMatchingController.lastHold('X (Hold) - A\nY (Hold) - B'));
    }

    // CM-TC-016 (09-12-2026): a match whose candidate was deleted is not shown or counted
    @isTest
    static void matchesWithoutCandidateAreLeftOut() {
        Opportunity j = job();
        insert new Job_Match__c(Opportunity_Name__c = j.Id, Match_Score__c = 99, Quick_Fit_Score__c = 99,
            Match_Status__c = 'AI Scored', Match_Key__c = 'orphan-' + String.valueOf(j.Id).left(15));
        for (CandidateMatchingController.JobRow r : CandidateMatchingController.getJobs(false)) {
            if (r.id == j.Id) {
                System.assertNotEquals(99, r.best, 'the orphan 99 is not the best match');
                System.assert(r.eligible <= 2, 'the orphan is not counted');
            }
        }
        List<MatchCenterController.MatchRow> rows = MatchCenterController.getMatches(j.Id, null, null);
        System.assertEquals(2, rows.size());
        for (MatchCenterController.MatchRow m : rows) System.assertNotEquals(null, m.candidateId);
    }

    // CM-TC-018 (09-12-2026): Re-score shows how many Einstein calls it will make
    @isTest
    static void rescoreEstimateCountsChangedTopMatches() {
        Opportunity j = job();
        System.assertEquals(2, CandidateMatchingController.estimateRescoreCalls(j.Id), 'two top matches without an AI answer');
        Opportunity held = [SELECT Id FROM Opportunity WHERE Name = 'Java Developer' LIMIT 1];
        System.assertEquals(JobMatchEngine.settings().topPerJob, CandidateMatchingController.estimateRescoreCalls(held.Id), 'never scored: up to the top N');
        System.assertEquals(0, CandidateMatchingController.estimateRescoreCalls(null));

        // an AI answer for unchanged input is not counted again
        Job_Match__c m = [SELECT Id, Candidate_Name__c FROM Job_Match__c WHERE Opportunity_Name__c = :j.Id AND Candidate_Name__r.Name = 'Priya Sharma'];
        String jobText = JobMatchEngine.jobText(JobMatchEngine.jobProfile(JobMatchEngine.queryJobs(new Set<Id>{ j.Id }, false)[0]));
        String personText = JobMatchEngine.personText(JobMatchEngine.personProfile(JobMatchEngine.queryPeople(new Set<Id>{ m.Candidate_Name__c })[0]));
        update new Job_Match__c(Id = m.Id, AI_Fit_Score__c = 80, AI_Input_Hash__c = JobMatchEngine.fingerprint(jobText, personText));
        System.assertEquals(1, CandidateMatchingController.estimateRescoreCalls(j.Id));
    }
}
