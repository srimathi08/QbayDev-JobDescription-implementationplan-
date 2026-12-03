@isTest
private class LinkedInRetentionJobTest {

    @isTest
    static void clearsOldLinkedInDataOnly() {
        Account client = new Account(Name = 'Client Co', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        insert client;
        Account oldCand = LinkedInFetchControllerTest.candidate(true);
        Account newCand = new Account(Name = 'Fresh Person', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Candidates'),
            LinkedIn_Status__c = 'Captured', LinkedIn_Skills__c = 'Apex', LinkedIn_Captured_On__c = Datetime.now());
        insert newCand;
        oldCand.LinkedIn_Status__c = 'Captured';
        oldCand.LinkedIn_Skills__c = 'Apex';
        oldCand.LinkedIn_Captured_On__c = Datetime.now().addMonths(-(LinkedInRetentionJob.retentionMonths() + 1));
        update oldCand;

        Opportunity job = new Opportunity(Name = 'Dev', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30), Generate_Match__c = 'Ignore');
        insert job;
        insert new Job_Match__c(Candidate_Name__c = oldCand.Id, Opportunity_Name__c = job.Id, Match_Score__c = 80,
            LinkedIn_Match_Score__c = 60, Verified_Score__c = 66, Score_Verdict__c = 'Resume overstated',
            LinkedIn_Scored_On__c = Datetime.now(), Match_Key__c = JobMatchEngine.key(job.Id, oldCand.Id));

        Test.startTest();
        new LinkedInRetentionJob().execute((SchedulableContext) null);
        Test.stopTest();

        Account o = [SELECT LinkedIn_Status__c, LinkedIn_Skills__c, LinkedIn_Captured_On__c, Designation__c FROM Account WHERE Id = :oldCand.Id];
        System.assertEquals('Not captured', o.LinkedIn_Status__c);
        System.assertEquals(null, o.LinkedIn_Skills__c);
        System.assertEquals('Salesforce Developer', o.Designation__c, 'resume data kept');
        System.assertEquals('Apex', [SELECT LinkedIn_Skills__c FROM Account WHERE Id = :newCand.Id].LinkedIn_Skills__c);
        Job_Match__c m = [SELECT Match_Score__c, LinkedIn_Match_Score__c, Score_Verdict__c FROM Job_Match__c LIMIT 1];
        System.assertEquals(80, m.Match_Score__c);
        System.assertEquals(null, m.LinkedIn_Match_Score__c);
        System.assertEquals(null, m.Score_Verdict__c);
    }
}
