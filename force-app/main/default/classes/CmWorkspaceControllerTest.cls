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
    static void countsPerTab() {
        Map<String, Integer> acc = CmWorkspaceController.countTabs('Account', new Map<String, String>{
            'clients' => 'Direct_Customers,Indirect_Customers', 'cand' => 'Candidates', 'all' => '' }, new Map<String, String>{ 'OwnerId' => UserInfo.getUserId() });
        System.assertEquals(1, acc.get('clients'));
        System.assertEquals(1, acc.get('cand'));
        System.assertEquals(2, acc.get('all'));
        Map<String, Integer> opp = CmWorkspaceController.countTabs('Opportunity', new Map<String, String>{
            'res' => 'Resourcing|open', 'won' => '|won', 'bad' => '|nope' }, null);
        System.assertEquals(1, opp.get('res'));
        System.assertEquals(0, opp.get('won'));
        System.assert(!opp.containsKey('bad'), 'unknown filter skipped');
        System.assertEquals(0, CmWorkspaceController.countTabs('Account', null, null).size());
        try {
            CmWorkspaceController.countTabs('User', new Map<String, String>(), null);
            System.assert(false, 'should refuse');
        } catch (AuraHandledException e) {
            System.assert(true);
        }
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
        // CM-R4: Chatter is on for Lead, so a lead can take posts
        System.assertEquals(true, lr.canPost);
        CmWorkspaceController.postFeed(l.Id, 'Called, interested in Q1', null);
        Contact person = [SELECT Id FROM Contact LIMIT 1];
        try {
            CmWorkspaceController.postFeed(person.Id, 'x', null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('leads only'), e.getMessage());
        }
        try {
            CmWorkspaceController.getRelated(null);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('No record'));
        }
    }


    /** CM-R4: emails in the drawer's Activity (Account / Opportunity by RelatedToId, Lead by EmailMessageRelation), email tasks */
    @isTest
    static void emailHistoryInActivity() {
        Opportunity job = [SELECT Id, AccountId FROM Opportunity LIMIT 1];
        Lead l = [SELECT Id FROM Lead LIMIT 1];
        l.Email = 'lead@example.com';
        update l;
        insert new List<EmailMessage>{
            new EmailMessage(Subject = 'Profiles for the role', ToAddress = 'client@example.com', FromAddress = 'me@example.com',
                TextBody = 'x', Incoming = false, Status = '3', RelatedToId = job.Id, MessageDate = System.now()),
            new EmailMessage(Subject = 'Re: renewal', ToAddress = 'me@example.com', FromAddress = 'client@example.com',
                TextBody = 'x', Incoming = true, Status = '0', RelatedToId = job.AccountId, MessageDate = System.now())
        };
        EmailMessage toLead = new EmailMessage(Subject = 'Intro', ToAddress = 'lead@example.com', FromAddress = 'me@example.com',
            TextBody = 'x', Incoming = false, Status = '5');
        insert toLead;
        insert new EmailMessageRelation(EmailMessageId = toLead.Id, RelationId = l.Id, RelationType = 'ToAddress');
        insert new Task(Subject = 'Email: profiles', WhatId = job.Id, TaskSubtype = 'Email', Status = 'Completed');

        CmWorkspaceController.Related o = CmWorkspaceController.getRelated(job.Id);
        System.assertEquals(1, o.emails.size(), 'the email on the opportunity');
        System.assertEquals('Profiles for the role', o.emails[0].title);
        System.assert(o.emails[0].sub.startsWith('Outgoing'), o.emails[0].sub);
        System.assert(o.emails[0].sub.contains('client@example.com'), o.emails[0].sub);
        Boolean emailTask = false;
        for (CmWorkspaceController.Row r : o.activity) {
            if (r.title == 'Email: profiles') emailTask = r.sub.startsWith('Email');
        }
        System.assert(emailTask, 'an email task shows as Email');

        CmWorkspaceController.Related a = CmWorkspaceController.getRelated(job.AccountId);
        System.assertEquals(1, a.emails.size());
        System.assert(a.emails[0].sub.startsWith('Incoming'), a.emails[0].sub);

        CmWorkspaceController.Related lr = CmWorkspaceController.getRelated(l.Id);
        System.assertEquals(1, lr.emails.size(), 'the email related to the lead');
        System.assertEquals('Intro', lr.emails[0].title);

        Contact person = [SELECT Id FROM Contact LIMIT 1];
        System.assertEquals(0, CmWorkspaceController.emailsFor(person.Id, 'Contact').size(), 'other objects: none');
    }
    @isTest
    static void engageTasksEventsAndCompletion() {
        Opportunity job = [SELECT Id, AccountId FROM Opportunity LIMIT 1];
        Task late = new Task(WhatId = job.Id, Subject = 'Chase feedback', Status = 'Open', ActivityDate = Date.today().addDays(-2));
        Task soon = new Task(WhatId = job.Id, Subject = 'Send profiles', Status = 'Open', ActivityDate = Date.today());
        insert new List<Task>{ late, soon };

        Set<Id> ids = new Set<Id>();
        Boolean hasEvent = false;
        for (CmWorkspaceController.ActivityRow r : CmWorkspaceController.getActivities('mine')) {
            ids.add(r.id);
            if (r.kind == 'event') hasEvent = true;
        }
        System.assert(ids.contains(late.Id) && ids.contains(soon.Id), 'open tasks listed');
        System.assert(hasEvent, 'upcoming event listed');

        Boolean lateFound = false;
        for (CmWorkspaceController.ActivityRow r : CmWorkspaceController.getActivities('overdue')) {
            System.assert(r.overdue, 'only overdue rows');
            if (r.id == late.Id) lateFound = true;
        }
        System.assert(lateFound);
        System.assertNotEquals(null, CmWorkspaceController.getActivities('week'));
        System.assertNotEquals(null, CmWorkspaceController.getActivities(null));

        CmWorkspaceController.completeTask(late.Id);
        System.assertEquals(true, [SELECT IsClosed FROM Task WHERE Id = :late.Id].IsClosed);
        try {
            CmWorkspaceController.getActivities('everything');
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Unknown view'));
        }
        try {
            CmWorkspaceController.completeTask(job.Id);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Choose a task'));
        }
    }

    @isTest
    static void teamFeedOnAccountsAndOpportunities() {
        Opportunity job = [SELECT Id, AccountId FROM Opportunity LIMIT 1];
        Boolean chatterOn = true;
        try {
            CmWorkspaceController.postFeed(job.Id, 'Need two more profiles', null);
            CmWorkspaceController.postFeed(job.AccountId, 'Renewal next month', null);
        } catch (Exception e) {
            chatterOn = false;
        }
        List<CmWorkspaceController.FeedRow> all = CmWorkspaceController.getTeamFeed(null, null);
        List<CmWorkspaceController.FeedRow> one = CmWorkspaceController.getTeamFeed(job.Id, 10);
        if (chatterOn) {
            System.assert(all.size() >= 2, 'both posts (automation may add more)');
            System.assert(one.size() >= 1);
            System.assertEquals('Opportunity', one[0].parentType);
        }
        Lead l = [SELECT Id FROM Lead LIMIT 1];
        try {
            CmWorkspaceController.getTeamFeed(l.Id, 10);
            System.assert(false);
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('accounts and opportunities'));
        }
    }

    @isTest
    static void sentMessagesList() {
        List<SObject> rows = CmWorkspaceController.getRecords('Candidate_Communication__c',
            new List<String>{ 'Channel__c', 'Delivery_Status__c', 'Recipient__c', 'Sent_Date__c', 'Candidate_Account__r.Name', 'CreatedBy.Name' },
            null, 'Priya', null, new Map<String, String>{ 'Channel__c' => 'Email' }, 30, 50);
        System.assertEquals(0, rows.size());
    }

    @isTest
    static void recordKindTellsWhereARecordOpens() {
        Account cand = [SELECT Id FROM Account WHERE Name = 'Priya Sharma'];
        Account client = [SELECT Id FROM Account WHERE Name = 'Client Co'];
        Opportunity job = [SELECT Id FROM Opportunity WHERE Name = 'Salesforce Developer'];
        Lead l = [SELECT Id FROM Lead LIMIT 1];
        Contact c = [SELECT Id FROM Contact LIMIT 1];
        Job_Description__c jdLinked = new Job_Description__c(Opportunity__c = job.Id);
        Job_Description__c jdAlone = new Job_Description__c();
        insert new List<Job_Description__c>{ jdLinked, jdAlone };
        Test.startTest();
        System.assertEquals('candidate', CmWorkspaceController.recordKind(cand.Id).kind);
        System.assertEquals('client', CmWorkspaceController.recordKind(client.Id).kind);
        CmWorkspaceController.RecordKind j = CmWorkspaceController.recordKind(job.Id);
        System.assertEquals('job', j.kind);
        System.assertEquals(job.Id, j.jobId);
        System.assertEquals('lead', CmWorkspaceController.recordKind(l.Id).kind);
        CmWorkspaceController.RecordKind ck = CmWorkspaceController.recordKind(c.Id);
        System.assertEquals('record', ck.kind);
        System.assertEquals('Contact', ck.objectApiName);
        System.assertEquals(job.Id, CmWorkspaceController.recordKind(jdLinked.Id).jobId);
        CmWorkspaceController.RecordKind alone = CmWorkspaceController.recordKind(jdAlone.Id);
        System.assertEquals('record', alone.kind);
        System.assertNotEquals(null, alone.note);
        delete l;
        try {
            CmWorkspaceController.recordKind(l.Id);
            System.assert(false, 'a deleted record must be refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('deleted'), e.getMessage());
        }
        Test.stopTest();
    }

    @isTest
    static void teamFeedPostsCanHaveFilesAndComments() {
        // 22-12-2026 (QA CM-CHT-005 / CM-CHT-006)
        Opportunity job = [SELECT Id FROM Opportunity WHERE Name = 'Salesforce Developer' LIMIT 1];
        ContentVersion v = new ContentVersion(Title = 'Client brief', PathOnClient = 'Client brief.pdf', VersionData = Blob.valueOf('%PDF-1.4 brief'));
        insert v;
        Id docId = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :v.Id].ContentDocumentId;
        Test.startTest();
        CmWorkspaceController.postFeedWithFile(job.Id, 'Brief attached', null, docId);
        CmWorkspaceController.postFeedWithFile(job.Id, 'Plain post', null, null);
        List<CmWorkspaceController.FeedRow> rows = CmWorkspaceController.getTeamFeed(job.Id, 10);
        CmWorkspaceController.FeedRow withFile;
        for (CmWorkspaceController.FeedRow r : rows) if (r.fileId != null) withFile = r;
        Assert.isNotNull(withFile, 'the file post is listed');
        Assert.areEqual(docId, withFile.fileId);
        Assert.areEqual('Client brief.pdf', withFile.fileName);
        CmWorkspaceController.addFeedComment(withFile.id, 'Thanks, shared with the team');
        Test.stopTest();
        for (CmWorkspaceController.FeedRow r : CmWorkspaceController.getTeamFeed(job.Id, 10)) {
            if (r.id == withFile.id) {
                Assert.areEqual(1, r.commentList.size());
                Assert.areEqual('Thanks, shared with the team', r.commentList[0].text);
            }
        }
        try {
            CmWorkspaceController.addFeedComment(withFile.id, ' ');
            Assert.fail('blank comment must be refused');
        } catch (AuraHandledException e) {
            Assert.isTrue(true);
        }
    }
}