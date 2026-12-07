@isTest
private class CmSearchControllerTest {

    @testSetup
    static void setup() {
        Account client = new Account(Name = 'Client Co', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        insert client;
        Id candRt = LinkedInFetchControllerTest.rt('Account', 'Candidates');
        insert new List<Account>{
            new Account(Name = 'Srimathi Saravanan', RecordTypeId = candRt, Designation__c = 'Salesforce Developer', Current_Location__c = 'Chennai'),
            new Account(Name = 'Priya Sharma', RecordTypeId = candRt, Designation__c = 'QA Engineer', Current_Location__c = 'Pune')
        };
        insert new Opportunity(Name = 'Salesforce Developer', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30), Job_Location__c = 'Chennai',
            Skills_Required__c = 'Apex, LWC', Experience_Required__c = '3-8 years', Role_Required__c = 'Salesforce Developer',
            Job_Description__c = 'Salesforce developer.', Generate_Match__c = 'Ignore');
    }

    @isTest
    static void findsJobsAndCandidatesByText() {
        CmSearchController.Results r = CmSearchController.search('salesforce');
        Assert.areEqual(1, r.jobs.size(), 'job by name');
        Assert.areEqual('Salesforce Developer', r.jobs[0].name);
        Assert.isTrue(r.jobs[0].sub.contains('Client Co'), 'sub shows the client');
        Assert.areEqual(1, r.candidates.size(), 'candidate by designation');
        Assert.areEqual('Srimathi Saravanan', r.candidates[0].name);
    }

    @isTest
    static void findsCandidateByNameAndLocation() {
        Assert.isTrue(names(CmSearchController.search('srimathi').candidates).contains('Srimathi Saravanan'));
        Set<String> pune = names(CmSearchController.search('pune').candidates);
        Assert.isTrue(pune.contains('Priya Sharma'), 'location match');
        Assert.isFalse(pune.contains('Srimathi Saravanan'), 'Chennai candidate is not a Pune hit');
    }

    static Set<String> names(List<CmSearchController.Hit> hits) {
        Set<String> out = new Set<String>();
        for (CmSearchController.Hit h : hits) out.add(h.name);
        return out;
    }
    @isTest
    static void usesSearchIndexForOtherFields() {
        Opportunity job = [SELECT Id FROM Opportunity LIMIT 1];
        Test.setFixedSearchResults(new List<Id>{ job.Id });
        CmSearchController.Results r = CmSearchController.search('Apex');
        Assert.areEqual(1, r.jobs.size(), 'skills reach the job through SOSL');
    }

    @isTest
    static void ignoresShortOrEmptyTerms() {
        Assert.areEqual(0, CmSearchController.search(null).jobs.size());
        Assert.areEqual(0, CmSearchController.search(' a ').candidates.size());
    }
}
