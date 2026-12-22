@IsTest
private class JobMatchCleanupTest {
    static Id candidateType() {
        return Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId();
    }

    @TestSetup
    static void setup() {
        Account client = new Account(Name = 'Cleanup QA Client', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        Account p1 = new Account(Name = 'Cleanup Person One', RecordTypeId = candidateType());
        Account p2 = new Account(Name = 'Cleanup Person Two', RecordTypeId = candidateType());
        insert new List<Account>{ client, p1, p2 };
        Opportunity o = new Opportunity(Name = 'Cleanup QA Job', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'), AccountId = client.Id, StageName = 'Discovery',
            CloseDate = Date.today().addDays(30), Generate_Match__c = 'Ignore');
        insert o;
        insert new List<Job_Match__c>{
            new Job_Match__c(Opportunity_Name__c = o.Id, Candidate_Name__c = p1.Id, Match_Key__c = o.Id + '-' + p1.Id),
            new Job_Match__c(Opportunity_Name__c = o.Id, Candidate_Name__c = p2.Id, Match_Key__c = o.Id + '-' + p2.Id)
        };
    }

    @IsTest
    static void deletingAJobDeletesItsMatches() {
        Opportunity o = [SELECT Id FROM Opportunity WHERE Name = 'Cleanup QA Job'];
        Test.startTest();
        delete o;
        Test.stopTest();
        Assert.areEqual(0, [SELECT COUNT() FROM Job_Match__c], 'match rows go with their job');
    }

    @IsTest
    static void deletingAPersonDeletesTheirMatches() {
        Account p1 = [SELECT Id FROM Account WHERE Name = 'Cleanup Person One'];
        Test.startTest();
        delete p1;
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM Job_Match__c], 'only the other person\'s row is left');
    }

    @IsTest
    static void batchRemovesRowsLeftWithoutAJob() {
        Job_Match__c m = [SELECT Id FROM Job_Match__c LIMIT 1];
        m.Opportunity_Name__c = null;
        update m;
        Test.startTest();
        System.schedule('Job match cleanup test', '0 0 3 * * ?', new JobMatchCleanup());
        Database.executeBatch(new JobMatchCleanup(), 2000);
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM Job_Match__c], 'the row without a job is removed');
        Assert.isTrue(JobMatchCleanup.roomLeft() > 0, 'room is left for the delete');
    }
}
