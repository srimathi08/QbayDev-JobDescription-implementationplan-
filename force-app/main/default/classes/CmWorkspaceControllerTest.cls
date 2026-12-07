@isTest
private class CmWorkspaceControllerTest {

    @testSetup
    static void setup() {
        Account client = new Account(Name = 'Client Co', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Direct_Customers'));
        Account cand = new Account(Name = 'Priya Sharma', RecordTypeId = LinkedInFetchControllerTest.rt('Account', 'Candidates'),
            Designation__c = 'QA Engineer');
        insert new List<Account>{ client, cand };
        Opportunity job = new Opportunity(Name = 'Salesforce Developer', RecordTypeId = LinkedInFetchControllerTest.rt('Opportunity', 'Resourcing'),
            AccountId = client.Id, StageName = 'Discovery', CloseDate = Date.today().addDays(30), Generate_Match__c = 'Ignore');
        insert job;
        Contact c = new Contact(LastName = 'Manager', AccountId = client.Id, Email = 'manager@example.com');
        insert c;
        insert new OpportunityContactRole(OpportunityId = job.Id, ContactId = c.Id, Role = 'Decision Maker', IsPrimary = true);
        insert new Presented_Candidate__c(Opportunity__c = job.Id, Candidate_Name__c = cand.Id, Status__c = 'Presented');
        insert new Task(WhatId = job.Id, Subject = 'Call with client', Status = 'Completed', TaskSubtype = 'Call');
        insert new Event(WhatId = client.Id, Subject = 'Kick-off', StartDateTime = Datetime.now().addDays(1), EndDateTime = Datetime.now().addDays(1).addHours(1));
        insert new Lead(LastName = 'Lead Person', Company = 'Lead Co', Status = 'Open - Not Contacted');
    }

    @isTest
    static void listsByRecordTypeSearchAndFilter() {
        List<SObject> clients = CmWorkspaceController.getRecords('Account', new List<String>{ 'Phone', 'RecordType.Name', 'Owner.Name', 'Bad_Field__c', 'Hack.Path' },
            new List<String>{ 'Direct_Customers' }, null, null, null, null, 50);
        System.assertEquals(1, clients.size());
        System.assertEquals('Client Co', clients[0].get('Name'));

        List<SObject> found = CmWorkspaceController.getRecords('Account', null, null, 'priya', null, null, 30, null);
        System.assertEquals(1, found.size(), 'search by name, created in the last 30 days');

        List<SObject> open = CmWorkspaceController.getRecords('Opportunity', new List<String>{ 'StageName', 'Account.Name' },
            new List<String>{ 'Resourcing' }, 'client', 'open', new Map<String, String>{ 'StageName' => 'Discovery', 'Is_On_Hold__c' => 'false' }, null, 10);
        System.assertEquals(1, open.size(), 'search matches the account name too');
        System.assertEquals(0, CmWorkspaceController.getRecords('Opportunity', null, null, null, 'won', null, null, null).size());
        System.assertEquals(1, CmWorkspaceController.getRecords('Lead', new List<String>{ 'Company' }, null, null, 'mine', null, null, null).size());
    }

    @isTest
    static void refusesUnknownObjectsAndFilters() {
        try {
            CmWorkspaceController.getRecords('User', null, null, null, null, null, null, null);
            System.assert(false, 'User is not allowed');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not available'));
        }
        try {
            CmWorkspaceController.getRecords('Account', null, null, null, 'drop', null, null, null);
            System.assert(false, 'unknown filter');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Unknown filter'));
        }
        try {
            CmWorkspaceController.getRecordTypes('User');
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Not available'));
        }
    }

    @isTest
    static void recordTypesAreListed() {
        List<CmWorkspaceController.RecordTypeRow> rts = CmWorkspaceController.getRecordTypes('Opportunity');
        Set<String> names = new Set<String>();
        for (CmWorkspaceController.RecordTypeRow r : rts) names.add(r.devName);
        System.assert(names.contains('Resourcing'));
    }

    @isTest
    static void relatedForAccountOpportunityAndLead() {
        Opportunity job = [SELECT Id, AccountId FROM Opportunity LIMIT 1];
        CmWorkspaceController.Related o = CmWorkspaceController.getRelated(job.Id);
        System.assertEquals(3, o.sections.size());
        System.assertEquals(1, o.sections[0].rows.size(), 'one contact role');
        System.assertEquals(1, o.sections[1].rows.size(), 'one presented');
        System.assert(o.activity.size() >= 1, 'the task (automation may add more)');

        CmWorkspaceController.postFeed(job.Id, 'Client wants two more profiles', null);
        o = CmWorkspaceController.getRelated(job.Id);
        if (o.canPost) System.assertEquals(1, o.feed.size());

        CmWorkspaceController.Related a = CmWorkspaceController.getRelated(job.AccountId);
        System.assertEquals(3, a.sections.size());
        System.assertEquals(1, a.sections[0].rows.size(), 'one contact');
        System.assert(a.activity.size() >= 1, 'the event');

        Account cand = [SELECT Id FROM Account WHERE Name = 'Priya Sharma'];
        System.assertEquals(1, CmWorkspaceController.getRelated(cand.Id).sections[2].rows.size(), 'presented for the candidate');

        Lead l = [SELECT Id FROM Lead LIMIT 1];
        CmWorkspaceController.Related lr = CmWorkspaceController.getRelated(l.Id);
        System.assertEquals(0, lr.sections.size());
        System.assertEquals(false, lr.canPost);
        try {
            CmWorkspaceController.postFeed(l.Id, 'x', null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('accounts and opportunities'));
        }
        try {
            CmWorkspaceController.getRelated(null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('No record'));
        }
    }
}
