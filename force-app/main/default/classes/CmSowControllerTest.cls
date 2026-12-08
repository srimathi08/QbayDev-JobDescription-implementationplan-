@isTest
private class CmSowControllerTest {

    @testSetup
    static void setup() {
        Account client = new Account(Name = 'Client Co', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        insert client;
        Id candRt = LinkedInFetchControllerTest.rt('Account', 'Candidates');
        Account joined = new Account(Name = 'Ravi Kumar', RecordTypeId = candRt);
        Account presented = new Account(Name = 'Priya Sharma', RecordTypeId = candRt);
        insert new List<Account>{ joined, presented };
        Opportunity job = new Opportunity(Name = 'Salesforce Developer', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30), Job_Location__c = 'Chennai',
            Skills_Required__c = 'Apex, LWC', Experience_Required__c = '3-8 years', Role_Required__c = 'Salesforce Developer',
            Job_Description__c = 'Salesforce developer.', Generate_Match__c = 'Ignore');
        insert job;
        insert new List<Presented_Candidate__c>{
            new Presented_Candidate__c(Opportunity__c = job.Id, Candidate_Name__c = joined.Id, Status__c = 'Joined', Joining_Date__c = Date.today()),
            new Presented_Candidate__c(Opportunity__c = job.Id, Candidate_Name__c = presented.Id, Status__c = 'Presented')
        };
        insert new SOW__c(Name = 'SOW 1', Opportunity_Name__c = job.Id, Customer__c = client.Id, Status__c = 'Draft');
    }

    @isTest
    static void countsOpenJobs() {
        CmSowController.Counts c = CmSowController.jobCounts();
        Assert.areEqual(1, c.team, 'one open recruiting job');
        Assert.areEqual(1, c.mine, 'the test user owns it');
    }

    @isTest
    static void contextListsJoinedPeopleAndSows() {
        Opportunity job = [SELECT Id, AccountId FROM Opportunity LIMIT 1];
        CmSowController.Context ctx = CmSowController.getSowContext(job.Id);
        Assert.areEqual(job.AccountId, ctx.accountId);
        Assert.areEqual(1, ctx.people.size(), 'only the joined candidate');
        Assert.areEqual('Ravi Kumar', ctx.people[0].name);
        Assert.areEqual(1, ctx.sows.size());
        Assert.isTrue(ctx.canCreate, 'someone joined, so an SOW can be made');
        Assert.isFalse(ctx.won);
    }

    @isTest
    static void noJobNoContext() {
        CmSowController.Context ctx = CmSowController.getSowContext(null);
        Assert.isNull(ctx.jobId);
        Assert.isFalse(ctx.canCreate);
    }
}
