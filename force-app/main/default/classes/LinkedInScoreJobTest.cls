@isTest
private class LinkedInScoreJobTest {

    @testSetup
    static void setup() {
        Account client = new Account(Name = 'Client Co', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        insert client;
        Account cand = LinkedInFetchControllerTest.candidate(true);
        Opportunity job = new Opportunity(Name = 'Salesforce Developer', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30),
            Skills_Required__c = 'Apex, LWC, SOQL, Integration', Experience_Required__c = '3-8 years', Job_Location__c = 'Chennai',
            Role_Required__c = 'Salesforce Developer', Job_Description__c = 'Salesforce developer for Apex and LWC.',
            Generate_Match__c = 'Ignore');
        insert job;
        insert new Job_Match__c(Candidate_Name__c = cand.Id, Opportunity_Name__c = job.Id, Match_Score__c = 90,
            Quick_Fit_Score__c = 90, Match_Key__c = JobMatchEngine.key(job.Id, cand.Id));
    }

    @isTest
    static void verdictRules() {
        System.assertEquals('Consistent', LinkedInScoreJob.verdict(80, 75, false).verdict);
        System.assertEquals(78, LinkedInScoreJob.verdict(80, 75, false).verified);
        LinkedInScoreJob.Verdict over = LinkedInScoreJob.verdict(82, 58, false);
        System.assertEquals('Resume overstated', over.verdict);
        System.assertEquals(65, over.verified);
        LinkedInScoreJob.Verdict stronger = LinkedInScoreJob.verdict(50, 80, false);
        System.assertEquals('LinkedIn stronger', stronger.verdict);
        System.assertEquals(65, stronger.verified);
        LinkedInScoreJob.Verdict mismatch = LinkedInScoreJob.verdict(82, 77, true);
        System.assertEquals('Mismatch', mismatch.verdict);
        System.assertEquals(77, mismatch.verified);
        System.assertEquals('Unverified', LinkedInScoreJob.verdict(70, null, false).verdict);
        System.assertEquals(60, LinkedInScoreJob.verdict(null, 60, false).verified);
    }

    @isTest
    static void scoresLinkedInAndComparesWithResume() {
        Account cand = [SELECT Id FROM Account WHERE Name = 'Ravi Kumar' LIMIT 1];
        LinkedInScoreJob.mockFit = '{"score": 70, "strengths": "Apex", "gaps": "Integration"}';
        LinkedInScoreJob.mockCompare = '```json {"items":[{"item":"Integration","status":"resume_only"},{"item":"Apex","status":"both"},'
            + '{"item":"SOQL","status":"linkedin_only"}],"contradictions":["Acme Tech start 2019 on resume, 2021 on LinkedIn"]} ```';
        Test.startTest();
        LinkedInFetchController.saveProfile(cand.Id, LinkedInFetchControllerTest.PROFILE_JSON, false);
        Test.stopTest(); // runs LinkedInScoreJob

        Job_Match__c m = [SELECT Match_Score__c, LinkedIn_Quick_Fit__c, LinkedIn_AI_Fit__c, LinkedIn_Match_Score__c,
                                 Verified_Score__c, Score_Verdict__c, Verdict_Reasons__c, LinkedIn_Scored_On__c, Score_Gap__c
                          FROM Job_Match__c LIMIT 1];
        System.assertEquals(90, m.Match_Score__c, 'resume score never changes');
        System.assertNotEquals(null, m.LinkedIn_Quick_Fit__c);
        System.assertEquals(70, m.LinkedIn_AI_Fit__c);
        System.assertEquals(JobMatchEngine.blend(m.LinkedIn_Quick_Fit__c, 70), m.LinkedIn_Match_Score__c);
        System.assertEquals('Mismatch', m.Score_Verdict__c, m.Verdict_Reasons__c);
        System.assertEquals(Math.min(90, m.LinkedIn_Match_Score__c.intValue()), m.Verified_Score__c);
        System.assert(m.Verdict_Reasons__c.contains('Conflict: Acme Tech'), m.Verdict_Reasons__c);
        System.assert(m.Verdict_Reasons__c.contains('Resume only: Integration'), m.Verdict_Reasons__c);
        System.assertNotEquals(null, m.LinkedIn_Scored_On__c);

        LinkedInFetchController.Card c = LinkedInFetchController.getCard(cand.Id);
        System.assertEquals(1, c.rows.size());
        System.assertEquals('Mismatch', c.rows[0].verdict);
        System.assert(!c.scoringPending);
    }

    // 03-12-2026: Fetch again with the same profile must not leave the card waiting for a score that never comes
    @isTest
    static void unchangedRefetchIsNotLeftPending() {
        Account cand = [SELECT Id FROM Account WHERE Name = 'Ravi Kumar' LIMIT 1];
        LinkedInScoreJob.mockFit = '{"score": 70}';
        LinkedInScoreJob.mockCompare = '{"items":[],"contradictions":[]}';
        Test.startTest();
        LinkedInFetchController.SaveResult first = LinkedInFetchController.saveProfile(cand.Id, LinkedInFetchControllerTest.PROFILE_JSON, false);
        Test.stopTest();
        System.assert(first.scoring, first.message);

        LinkedInFetchController.SaveResult again = LinkedInFetchController.saveProfile(cand.Id, LinkedInFetchControllerTest.PROFILE_JSON, false);
        System.assert(again.saved);
        System.assert(again.unchanged);
        System.assert(!again.scoring, again.message);
        System.assert(!LinkedInFetchController.getCard(cand.Id).scoringPending, 'card must not spin');
    }

    @isTest
    static void failedAiStillGivesLinkedInQuickFitVerdict() {
        Account cand = [SELECT Id FROM Account WHERE Name = 'Ravi Kumar' LIMIT 1];
        LinkedInScoreJob.mockFit = '';
        LinkedInScoreJob.mockCompare = 'not json';
        Test.startTest();
        LinkedInFetchController.saveProfile(cand.Id, LinkedInFetchControllerTest.PROFILE_JSON, false);
        Test.stopTest();
        Job_Match__c m = [SELECT LinkedIn_AI_Fit__c, LinkedIn_Match_Score__c, LinkedIn_Quick_Fit__c, Score_Verdict__c, Verdict_Reasons__c FROM Job_Match__c LIMIT 1];
        System.assertEquals(null, m.LinkedIn_AI_Fit__c);
        System.assertEquals(m.LinkedIn_Quick_Fit__c, m.LinkedIn_Match_Score__c);
        System.assertNotEquals(null, m.Score_Verdict__c);
        System.assert(m.Verdict_Reasons__c.contains('failed'), m.Verdict_Reasons__c);
    }

    @isTest
    static void skipsCandidatesWithoutCapturedProfile() {
        Account cand = [SELECT Id FROM Account WHERE Name = 'Ravi Kumar' LIMIT 1];
        Test.startTest();
        System.enqueueJob(new LinkedInScoreJob(cand.Id));
        Test.stopTest();
        System.assertEquals(null, [SELECT LinkedIn_Scored_On__c FROM Job_Match__c LIMIT 1].LinkedIn_Scored_On__c);
    }

    // ---- 10-12-2026: fewer LinkedIn AI calls (LI-1 .. LI-4) ----

    static Opportunity addJob(String name, String stage) {
        Account client = [SELECT Id FROM Account WHERE Name = 'Client Co' LIMIT 1];
        Account cand = [SELECT Id FROM Account WHERE Name = 'Ravi Kumar' LIMIT 1];
        Opportunity job = new Opportunity(Name = name, RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30),
            Skills_Required__c = 'Apex, LWC, SOQL, Integration', Experience_Required__c = '3-8 years', Job_Location__c = 'Chennai',
            Role_Required__c = 'Salesforce Developer', Job_Description__c = 'Salesforce developer for Apex and LWC.',
            Generate_Match__c = 'Ignore');
        insert job;
        if (stage != null) update new Opportunity(Id = job.Id, StageName = stage);
        insert new Job_Match__c(Candidate_Name__c = cand.Id, Opportunity_Name__c = job.Id, Match_Score__c = 85,
            Quick_Fit_Score__c = 85, Match_Key__c = JobMatchEngine.key(job.Id, cand.Id));
        return job;
    }

    static Account scoreOnce() {
        Account cand = [SELECT Id FROM Account WHERE Name = 'Ravi Kumar' LIMIT 1];
        LinkedInScoreJob.mockFit = '{"score": 70}';
        LinkedInScoreJob.mockCompare = '{"items":[{"item":"Integration","status":"resume_only"}],'
            + '"contradictions":["Acme Tech start 2019 on resume, 2021 on LinkedIn"]}';
        Test.startTest();
        LinkedInFetchController.saveProfile(cand.Id, LinkedInFetchControllerTest.PROFILE_JSON, false);
        Test.stopTest();
        return cand;
    }

    @isTest
    static void comparesOncePerCandidateAndVerdictsAgree() {
        addJob('Salesforce Developer 2', null);
        LinkedInScoreJob.testMaxAiJobs = 3;
        scoreOnce();
        System.assertEquals(3, LinkedInScoreJob.promptCalls, '2 job fits + 1 comparison (was 4)');
        for (Job_Match__c m : [SELECT LinkedIn_AI_Fit__c, Score_Verdict__c, Verdict_Reasons__c, LinkedIn_AI_Input_Hash__c FROM Job_Match__c]) {
            System.assertEquals(70, m.LinkedIn_AI_Fit__c);
            System.assertEquals('Mismatch', m.Score_Verdict__c, m.Verdict_Reasons__c);
            System.assert(m.Verdict_Reasons__c.contains('Conflict: Acme Tech'), m.Verdict_Reasons__c);
            System.assertNotEquals(null, m.LinkedIn_AI_Input_Hash__c);
        }
    }

    @isTest
    static void unchangedInputsReuseTheLastAnswer() {
        Account cand = scoreOnce();
        System.assertEquals(2, LinkedInScoreJob.promptCalls);
        LinkedInScoreJob.promptCalls = 0;
        LinkedInScoreJob.mockFit = '{"score": 10}'; // would change the score if it were called
        LinkedInScoreJob.run(cand.Id);              // Score now again, nothing changed
        System.assertEquals(0, LinkedInScoreJob.promptCalls, 'no prompt call when nothing changed');
        Job_Match__c m = [SELECT LinkedIn_AI_Fit__c, Score_Verdict__c, Verdict_Reasons__c FROM Job_Match__c LIMIT 1];
        System.assertEquals(70, m.LinkedIn_AI_Fit__c);
        System.assertEquals('Mismatch', m.Score_Verdict__c);
        System.assert(m.Verdict_Reasons__c.contains('Conflict: Acme Tech'), m.Verdict_Reasons__c);

        // the job changes -> checked again
        Opportunity job = [SELECT Id FROM Opportunity WHERE Name = 'Salesforce Developer' LIMIT 1];
        update new Opportunity(Id = job.Id, Skills_Required__c = 'Apex, LWC, SOQL, Integration, Flow');
        LinkedInScoreJob.run(cand.Id);
        System.assertEquals(2, LinkedInScoreJob.promptCalls);
        System.assertEquals(10, [SELECT LinkedIn_AI_Fit__c FROM Job_Match__c LIMIT 1].LinkedIn_AI_Fit__c);
    }

    @isTest
    static void closedJobsGetNoAiCall() {
        Opportunity job = [SELECT Id FROM Opportunity WHERE Name = 'Salesforce Developer' LIMIT 1];
        update new Opportunity(Id = job.Id, StageName = 'Closed Lost');
        scoreOnce();
        System.assertEquals(0, LinkedInScoreJob.promptCalls);
        Job_Match__c m = [SELECT LinkedIn_AI_Fit__c, LinkedIn_Quick_Fit__c, LinkedIn_Scored_On__c, Verdict_Reasons__c FROM Job_Match__c LIMIT 1];
        System.assertEquals(null, m.LinkedIn_AI_Fit__c);
        System.assertNotEquals(null, m.LinkedIn_Quick_Fit__c);
        System.assertNotEquals(null, m.LinkedIn_Scored_On__c, 'still scored, so the card does not wait');
        System.assert(m.Verdict_Reasons__c.contains('Job is closed'), m.Verdict_Reasons__c);
    }

    @isTest
    static void aiJobLimitComesFromMatchSetting() {
        addJob('Salesforce Developer 2', null);
        addJob('Salesforce Developer 3', null);
        LinkedInScoreJob.testMaxAiJobs = 1;
        scoreOnce();
        System.assertEquals(2, LinkedInScoreJob.promptCalls, '1 job fit + 1 comparison');
        System.assertEquals(1, [SELECT COUNT() FROM Job_Match__c WHERE LinkedIn_AI_Fit__c != null]);
        LinkedInScoreJob.testMaxAiJobs = null;
        System.assert(LinkedInScoreJob.maxAiJobs() >= 0);
    }
}