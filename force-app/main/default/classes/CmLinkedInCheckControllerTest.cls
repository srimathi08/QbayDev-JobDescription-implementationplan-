@isTest
private class CmLinkedInCheckControllerTest {

    @testSetup
    static void setup() {
        Account client = new Account(Name = 'Client Co', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        insert client;
        Id candRt = LinkedInFetchControllerTest.rt('Account', 'Candidates');
        Account fetched = new Account(Name = 'Ravi Kumar', RecordTypeId = candRt, Designation__c = 'Salesforce Developer',
            Years_of_Experience__c = '6 years', LinkedIn_Consent__c = true, LinkedIn_Status__c = 'Captured',
            LinkedIn_Skills__c = 'Apex\nLWC', LinkedIn_Headline__c = 'Salesforce Developer');
        Account notFetched = new Account(Name = 'Priya Sharma', RecordTypeId = candRt, Designation__c = 'QA Engineer');
        Account noMatch = new Account(Name = 'Anand New', RecordTypeId = candRt, LinkedIn_Status__c = 'Captured');
        insert new List<Account>{ fetched, notFetched, noMatch };
        Opportunity job = new Opportunity(Name = 'Salesforce Developer', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30),
            Skills_Required__c = 'Apex, LWC', Experience_Required__c = '3-8 years', Job_Location__c = 'Chennai',
            Role_Required__c = 'Salesforce Developer', Job_Description__c = 'Salesforce developer.', Generate_Match__c = 'Ignore');
        insert job;
        insert new List<Job_Match__c>{
            new Job_Match__c(Candidate_Name__c = fetched.Id, Opportunity_Name__c = job.Id, Match_Score__c = 80, Quick_Fit_Score__c = 80,
                Match_Status__c = 'AI Scored', Match_Key__c = JobMatchEngine.key(job.Id, fetched.Id)),
            new Job_Match__c(Candidate_Name__c = notFetched.Id, Opportunity_Name__c = job.Id, Match_Score__c = 72, Quick_Fit_Score__c = 72,
                Match_Status__c = 'AI Scored', Match_Key__c = JobMatchEngine.key(job.Id, notFetched.Id))
        };
    }

    static Map<String, CmLinkedInCheckController.Row> byName() {
        Map<String, CmLinkedInCheckController.Row> out = new Map<String, CmLinkedInCheckController.Row>();
        for (CmLinkedInCheckController.Row r : CmLinkedInCheckController.getRows()) out.put(r.candidateName, r);
        return out;
    }

    @isTest
    static void listsEveryCandidateWithGroupAndFits() {
        Map<String, CmLinkedInCheckController.Row> rows = byName();
        System.assert(rows.containsKey('Anand New'), 'a candidate without any job match is listed too');
        System.assertEquals('todo', rows.get('Ravi Kumar').grp);
        System.assertEquals(true, rows.get('Ravi Kumar').canScore);
        System.assertEquals(1, rows.get('Ravi Kumar').fits.size());
        System.assertEquals('Salesforce Developer', rows.get('Ravi Kumar').jobName);
        System.assertEquals('notfetched', rows.get('Priya Sharma').grp);
        System.assertEquals(false, rows.get('Priya Sharma').canScore);
        System.assertEquals('todo', rows.get('Anand New').grp);
        System.assertEquals(false, rows.get('Anand New').canScore, 'no job match: nothing to score');
        System.assertEquals(null, rows.get('Anand New').jobId);
    }

    @isTest
    static void scoredVerdictBecomesTheGroup() {
        Job_Match__c m = [SELECT Id FROM Job_Match__c WHERE Candidate_Name__r.Name = 'Ravi Kumar' LIMIT 1];
        m.LinkedIn_Match_Score__c = 40;
        m.Score_Verdict__c = 'Resume overstated';
        update m;
        System.assertEquals('Resume overstated', byName().get('Ravi Kumar').grp);
    }

    @isTest
    static void scoreNowQueuesOnlyFetchedWithMatchesAndRunsTheJob() {
        Map<String, CmLinkedInCheckController.Row> rows = byName();
        LinkedInScoreJob.mockFit = '{"score": 70}';
        LinkedInScoreJob.mockCompare = '{"items":[],"contradictions":[]}';
        Test.startTest();
        Integer n = CmLinkedInCheckController.scoreNow(new List<Id>{
            rows.get('Ravi Kumar').candidateId, rows.get('Priya Sharma').candidateId, rows.get('Anand New').candidateId });
        Test.stopTest();
        System.assertEquals(1, n, 'only Ravi has LinkedIn data and a match');
        Job_Match__c m = [SELECT LinkedIn_Scored_On__c FROM Job_Match__c WHERE Candidate_Name__r.Name = 'Ravi Kumar' LIMIT 1];
        System.assertNotEquals(null, m.LinkedIn_Scored_On__c, 'existing LinkedInScoreJob logic ran');
    }

    @isTest
    static void scoreNowRefusesEmptyTooManyAndNothingReady() {
        try {
            CmLinkedInCheckController.scoreNow(new List<Id>());
            System.assert(false, 'empty refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Select'));
        }
        List<Id> many = new List<Id>();
        Id one = byName().get('Priya Sharma').candidateId;
        for (Integer i = 0; i < 51; i++) many.add(one);
        try {
            CmLinkedInCheckController.scoreNow(many);
            System.assert(false, 'more than 50 refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('50'));
        }
        try {
            CmLinkedInCheckController.scoreNow(new List<Id>{ one });
            System.assert(false, 'not fetched refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('None'));
        }
    }

    @isTest
    static void bulkJobChainsWithoutFailingOnBadIds() {
        Test.startTest();
        System.enqueueJob(new CmLinkedInBulkScoreJob(new List<Id>{ byName().get('Anand New').candidateId, byName().get('Priya Sharma').candidateId }));
        System.enqueueJob(new CmLinkedInBulkScoreJob(null));
        CmLinkedInBulkScoreJob.failForTest = true;
        new CmLinkedInBulkScoreJob(new List<Id>{ byName().get('Ravi Kumar').candidateId }).execute(null);
        Test.stopTest();
        System.assert(true, 'no exception');
    }
}
