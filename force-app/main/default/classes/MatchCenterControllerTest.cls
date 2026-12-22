@isTest
private class MatchCenterControllerTest {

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
            Generate_Match__c = 'Ignore');
        insert job;
        insert new List<Job_Match__c>{
            new Job_Match__c(Candidate_Name__c = cand.Id, Opportunity_Name__c = job.Id, Match_Score__c = 92, Quick_Fit_Score__c = 92,
                LinkedIn_Match_Score__c = 25, Verified_Score__c = 25, Score_Verdict__c = 'Mismatch', Verdict_Reasons__c = 'Conflict: degree',
                LinkedIn_Scored_On__c = Datetime.now(), Match_Status__c = 'AI Scored', Match_Key__c = JobMatchEngine.key(job.Id, cand.Id)),
            new Job_Match__c(Candidate_Name__c = cand2.Id, Opportunity_Name__c = job.Id, Match_Score__c = 78, Quick_Fit_Score__c = 78,
                Match_Status__c = 'Error', Error_Message__c = 'AI failed', Match_Key__c = JobMatchEngine.key(job.Id, cand2.Id))
        };
        insert new FeedItem(ParentId = cand.Id, Body = 'Called the candidate.');
    }

    static Account cand() { return [SELECT Id FROM Account WHERE Name = 'Ravi Kumar' LIMIT 1]; }
    static Account client() { return [SELECT Id FROM Account WHERE Name = 'Client Co' LIMIT 1]; }
    static Opportunity job() { return [SELECT Id FROM Opportunity WHERE Name = 'Salesforce Developer' LIMIT 1]; }

    static MatchCenterController.Tile tile(MatchCenterController.View v, String key) {
        for (MatchCenterController.Tile t : v.tiles) if (t.key == key) return t;
        System.assert(false, 'tile missing: ' + key);
        return null;
    }

    @isTest
    static void tabViewCountsEveryTile() {
        MatchCenterController.View v = MatchCenterController.getView(null, null);
        System.assertEquals('tab', v.mode);
        System.assertEquals(8, v.tiles.size());
        System.assertEquals('1', tile(v, 'jobs').value);
        System.assertEquals('2', tile(v, 'best').value);
        System.assertEquals('1 strong 70+', tile(v, 'best').sub, 'only Priya: Ravi\'s Final is 25');
        System.assertEquals('1 / 2', tile(v, 'linkedin').value);
        System.assertEquals('1', tile(v, 'review').value);
        System.assertEquals(1, tile(v, 'chatter').badge);
        System.assertEquals(1, tile(v, 'auto').badge, 'one scoring error');
        System.assertEquals(1, v.jobOptions.size());

        System.assertEquals(2, MatchCenterController.getMatches(null, null, 'all').size());
        System.assertEquals(1, MatchCenterController.getMatches(null, null, 'review').size());
        System.assertEquals(1, MatchCenterController.getMatches(null, job().Id, 'unverified').size());
        System.assertEquals(1, MatchCenterController.getMatches(null, null, 'strong').size());
        System.assertEquals(1, MatchCenterController.getMatches(null, null, 'conflicts').size());

        List<MatchCenterController.JobRow> jobs = MatchCenterController.getJobs(null);
        System.assertEquals(1, jobs.size());
        System.assertEquals(2, jobs[0].matched);
        System.assertEquals(78, jobs[0].best);
        System.assertEquals(8, jobs[0].stepsTotal);
        System.assert(jobs[0].stepsDone >= 2, 'JD received and Matching run tick themselves');

        MatchCenterController.Automation a = MatchCenterController.getAutomation();
        System.assertEquals(1, a.errors);
        System.assertEquals(1, a.errorRows.size());
        System.assertEquals('AI failed', a.errorRows[0].explanation);

        System.assertEquals(1, MatchCenterController.getFeed(null, null).size());
        System.assertNotEquals(null, MatchCenterController.getChecklist(null, null));
        System.assertEquals(0, MatchCenterController.getItems(null, null, 'interviews').size());
    }

    @isTest
    static void jobModeUsesJobChecklist() {
        Id jobId = job().Id;
        MatchCenterController.View v = MatchCenterController.getView(jobId, null);
        System.assertEquals('job', v.mode);
        System.assertEquals(jobId, v.jobId);
        System.assertEquals('Job checklist', tile(v, 'checklist').label);
        System.assertEquals(2, MatchCenterController.getMatches(jobId, null, null).size());

        MatchCenterController.setStep(null, jobId, 'J2_Budget', true, 'Budget 12 LPA');
        List<MatchCenterController.Step> steps = MatchCenterController.getChecklist(null, jobId);
        MatchCenterController.Step budget;
        for (MatchCenterController.Step s : steps) if (s.key == 'J2_Budget') budget = s;
        System.assert(budget.done);
        System.assert(!budget.auto);
        System.assertEquals('Budget 12 LPA', budget.note);

        String text = MatchCenterController.shortlistText(jobId, true);
        System.assert(text.contains('Priya Sharma'), text);
        System.assert(!text.contains('Ravi Kumar'), 'Final 25 is not on the shortlist');
        System.assertEquals(1, [SELECT COUNT() FROM Hiring_Checklist_Item__c WHERE Step_Key__c = 'J4_Shortlist' AND Done__c = true]);
    }

    @isTest
    static void candidate360() {
        Account c = cand();
        Id jobId = job().Id;
        insert new ContentVersion(Title = 'Resume', PathOnClient = 'resume.pdf', VersionData = Blob.valueOf('pdf'),
            FirstPublishLocationId = c.Id);

        MatchCenterController.View v = MatchCenterController.getView(c.Id, null);
        System.assertEquals('candidate', v.mode);
        System.assertEquals('RK', v.initials);
        System.assertEquals(jobId, v.jobId, 'defaults to the best match');
        System.assertEquals('Mismatch', tile(v, 'linkedin').value);
        System.assertEquals('bad', tile(v, 'linkedin').tone);
        System.assertEquals('1', tile(v, 'documents').value);
        System.assertEquals(8, v.tiles.size());

        List<MatchCenterController.Step> steps = MatchCenterController.getChecklist(c.Id, jobId);
        System.assertEquals(9, steps.size());
        Map<String, MatchCenterController.Step> byKey = new Map<String, MatchCenterController.Step>();
        for (MatchCenterController.Step s : steps) byKey.put(s.key, s);
        System.assert(byKey.get('C1_Resume').auto, 'file on the record');
        System.assert(byKey.get('C2_Consent').done, 'consent ticked on the account');
        System.assert(byKey.get('C3_LinkedIn').done);
        System.assert(!byKey.get('C4_Review').done, 'Mismatch not reviewed yet');

        Job_Match__c m = [SELECT Id FROM Job_Match__c WHERE Candidate_Name__c = :c.Id LIMIT 1];
        MatchCenterController.markReviewed(m.Id, 'Sample resume, confirmed on call.');
        MatchCenterController.logCall(c.Id, jobId, null, 'Spoke for 10 minutes.');
        steps = MatchCenterController.getChecklist(c.Id, jobId);
        for (MatchCenterController.Step s : steps) byKey.put(s.key, s);
        System.assert(byKey.get('C4_Review').done);
        System.assert(byKey.get('C5_Screening').done);
        System.assertEquals(UserInfo.getName(), byKey.get('C5_Screening').doneBy);
        System.assertEquals(0, MatchCenterController.getMatches(null, null, 'review').size());

        MatchCenterController.postToFeed(c.Id, 'Shortlisted for the client call.', null);
        System.assertEquals(3, MatchCenterController.getFeed(c.Id, null).size(), 'setup post, review post, new post');
        List<MatchCenterController.Item> acts = MatchCenterController.getItems(c.Id, null, 'activity');
        System.assertEquals(1, acts.size());
        System.assertEquals('Call', acts[0].kind);
        System.assertEquals(1, MatchCenterController.getItems(c.Id, null, 'documents').size());
        System.assertEquals(1, MatchCenterController.getMatches(c.Id, null, null).size());

        insert new Presented_Candidate__c(Candidate_Name__c = c.Id, Opportunity__c = jobId, Status__c = 'Presented', Presented_To_Client__c = true);
        System.assertEquals(1, MatchCenterController.getItems(c.Id, null, 'pipeline').size());
        steps = MatchCenterController.getChecklist(c.Id, jobId);
        for (MatchCenterController.Step s : steps) byKey.put(s.key, s);
        System.assert(byKey.get('C7_Present').auto);
        System.assertEquals('Presented', MatchCenterController.getView(c.Id, jobId).status);
    }

    @isTest
    static void client360() {
        Account cl = client();
        MatchCenterController.View v = MatchCenterController.getView(cl.Id, null);
        System.assertEquals('client', v.mode);
        System.assertEquals('1', tile(v, 'jobs').value);
        System.assertEquals('2', tile(v, 'best').value);
        System.assertEquals('1', tile(v, 'strong').value);
        System.assertEquals('0 / 8', tile(v, 'checklist').value.replaceAll('^[0-9]+', '0'));
        System.assertEquals(1, MatchCenterController.getJobs(cl.Id).size());
        System.assertEquals(2, MatchCenterController.getMatches(cl.Id, null, null).size());
        System.assertEquals(0, MatchCenterController.getItems(cl.Id, null, 'presented').size());
        System.assertEquals(0, MatchCenterController.getItems(cl.Id, null, 'interviews').size());
    }

    @isTest
    static void guardsAndHelpers() {
        try {
            MatchCenterController.setStep(null, null, 'J1_JD', true, null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('job'), e.getMessage());
        }
        try {
            MatchCenterController.setStep(null, job().Id, 'Nope', true, null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Unknown'), e.getMessage());
        }
        try {
            MatchCenterController.postToFeed(cand().Id, ' ', null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Write'), e.getMessage());
        }
        try {
            MatchCenterController.getView([SELECT Id FROM Job_Match__c LIMIT 1].Id, null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Match Center'), e.getMessage());
        }
        System.assertEquals('?', MatchCenterController.initials(''));
        System.assertEquals('M', MatchCenterController.initials('Mithra'));
        Test.startTest();
        System.assertNotEquals(null, MatchCenterController.rescoreJob(job().Id));
        Test.stopTest();
    }

    @isTest
    static void rankingShowsWhereThePersonStands() {
        // 22-12-2026 (QA SM-L-001..012)
        Account ravi = cand();
        Account priya = [SELECT Id FROM Account WHERE Name = 'Priya Sharma' LIMIT 1];
        ravi.Status__c = 'Blacklist';
        ravi.Phone = '+91 98400 11201';
        priya.Phone = '98400 11201';
        update new List<Account>{ ravi, priya };
        Opportunity other = new Opportunity(Name = 'Other QA Job', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'), AccountId = client().Id, StageName = 'Discovery',
            CloseDate = Date.today().addDays(30), Generate_Match__c = 'Ignore');
        insert other;
        insert new Presented_Candidate__c(Candidate_Name__c = priya.Id, Opportunity__c = other.Id, Status__c = 'Joined', Joining_Date__c = Date.today().addDays(14));

        Map<Id, MatchCenterController.MatchRow> rows = new Map<Id, MatchCenterController.MatchRow>();
        for (MatchCenterController.MatchRow r : MatchCenterController.getMatches(job().Id, null, 'all')) rows.put(r.candidateId, r);
        Assert.areEqual('Blacklisted', rows.get(ravi.Id).unavailable);
        Assert.isTrue(rows.get(priya.Id).takenElsewhere, 'joined on another job');
        Assert.isTrue(rows.get(priya.Id).notes[0].startsWith('Joined · Other QA Job'), String.valueOf(rows.get(priya.Id).notes));
        Assert.isTrue(rows.get(ravi.Id).duplicateOf.contains('Priya Sharma'), 'same phone');

        Assert.areEqual('Inactive', MatchCenterController.unavailableReason('Inactive', null));
        Assert.areEqual('Not available', MatchCenterController.unavailableReason('Active', 'Not Available'));
        Assert.isNull(MatchCenterController.unavailableReason('Active', 'Available in 1 Week'));
    }

    @isTest
    static void equalScoresKeepOneOrder() {
        MatchCenterController.MatchRow a = new MatchCenterController.MatchRow();
        a.candidateName = 'Nisha'; a.finalScore = 90; a.aiChecked = false; a.quickFit = 90;
        MatchCenterController.MatchRow b = new MatchCenterController.MatchRow();
        b.candidateName = 'Priya'; b.finalScore = 90; b.aiChecked = true; b.quickFit = 95;
        MatchCenterController.MatchRow c = new MatchCenterController.MatchRow();
        c.candidateName = 'Arun'; c.finalScore = 90; c.aiChecked = true; c.quickFit = 95;
        List<MatchCenterController.MatchRow> l = new List<MatchCenterController.MatchRow>{ a, b, c };
        l.sort(new MatchCenterController.RankOrder());
        Assert.areEqual('Arun', l[0].candidateName, 'AI-checked, same quick fit: by name');
        Assert.areEqual('Priya', l[1].candidateName);
        Assert.areEqual('Nisha', l[2].candidateName, 'quick fit only comes after AI-checked');
    }
}