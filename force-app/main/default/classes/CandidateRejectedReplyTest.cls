@IsTest
private class CandidateRejectedReplyTest {

    static Account candidate(String name, String email) {
        Account a = new Account(Name = name, Personal_Email__c = email,
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        return a;
    }

    static Candidate_Communication__c root(Account a, String ref, String status) {
        Candidate_Communication__c c = new Candidate_Communication__c(Candidate_Account__c = a.Id, Channel__c = 'Email',
            Direction__c = 'Outbound', Source__c = 'Recruiter Console', Recipient__c = a.Personal_Email__c,
            Subject__c = 'Interview Round 1: Java Developer [' + ref + ']', Message_Body__c = 'Hello',
            Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Sent', Conversation_Ref__c = ref,
            Conversation_Status__c = status, Responsible_Recruiter__c = UserInfo.getUserId());
        insert c;
        return c;
    }

    static Messaging.InboundEmailResult reply(String fromAddr, String subject, String body) {
        Messaging.InboundEmail e = new Messaging.InboundEmail();
        e.fromAddress = fromAddr;
        e.subject = subject;
        e.plainTextBody = body;
        e.messageId = '<' + Crypto.getRandomInteger() + '@example.com>';
        return new ConnectInboundEmailHandler().handleInboundEmail(e, new Messaging.InboundEnvelope());
    }

    @IsTest
    static void replyWithoutReferenceJoinsTheLatestConversation() {
        Account a = candidate('No Ref Candidate', 'noref@example.com');
        Candidate_Communication__c r = root(a, 'QB-700001', 'Waiting for Candidate');
        Messaging.InboundEmailResult res = reply('NoRef@example.com', 'Re: Interview', 'Monday works.');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        System.assertEquals(1, [SELECT COUNT() FROM Candidate_Communication__c WHERE Parent_Communication__c = :r.Id AND Source__c = 'Email Reply']);
    }

    @IsTest
    static void unknownReferenceFallsBackToTheSender() {
        Account a = candidate('Old Ref Candidate', 'oldref@example.com');
        Candidate_Communication__c r = root(a, 'QB-700002', 'Waiting for Candidate');
        Messaging.InboundEmailResult res = reply('oldref@example.com', 'Re: Interview [QB-999999]', 'Still interested.');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        System.assertEquals(1, [SELECT COUNT() FROM Candidate_Communication__c WHERE Parent_Communication__c = :r.Id]);
    }

    @IsTest
    static void replyToClosedConversationReopensIt() {
        Account a = candidate('Closed Candidate', 'closed@example.com');
        Candidate_Communication__c r = root(a, 'QB-700003', 'Closed');
        Messaging.InboundEmailResult res = reply('closed@example.com', 'Re: Interview [QB-700003]', 'One more question.');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        System.assertEquals(1, [SELECT COUNT() FROM Candidate_Communication__c WHERE Parent_Communication__c = :r.Id]);
        System.assertEquals('Waiting for Recruiter', [SELECT Conversation_Status__c FROM Candidate_Communication__c WHERE Id = :r.Id].Conversation_Status__c);
    }

    @IsTest
    static void replyFromAnotherAddressIsShownAsUnverified() {
        Account a = candidate('Verified Candidate', 'verified@example.com');
        Candidate_Communication__c r = root(a, 'QB-700004', 'Waiting for Candidate');
        Messaging.InboundEmailResult res = reply('other.person@example.com', 'Re: Interview [QB-700004]', 'Replying from my work email.');
        System.assertEquals(false, res.success);
        System.assertEquals(ConnectInboundEmailHandler.UNVERIFIED_MESSAGE, res.message);
        System.assertEquals(0, [SELECT COUNT() FROM Candidate_Communication__c WHERE Parent_Communication__c = :r.Id]);
        List<FeedItem> posts = [SELECT Body, Visibility FROM FeedItem WHERE ParentId = :a.Id];
        System.assertEquals(1, posts.size());
        System.assert(posts[0].Body.startsWith('[Unverified reply] From: other.person@example.com'), posts[0].Body);
        System.assertEquals('InternalUsers', posts[0].Visibility);
    }

    @IsTest
    static void knownCandidateWithoutConversationIsKept() {
        Account a = candidate('Direct Candidate', 'direct@example.com');
        Messaging.InboundEmailResult res = reply('direct@example.com', 'My updated availability', 'Free from Monday.');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        Candidate_Communication__c c = [SELECT Direction__c, Source__c, Parent_Communication__c, Message_Body__c
            FROM Candidate_Communication__c WHERE Candidate_Account__c = :a.Id];
        System.assertEquals('Inbound', c.Direction__c);
        System.assertEquals('Email Reply', c.Source__c);
        System.assertEquals(null, c.Parent_Communication__c);
        System.assertEquals('Free from Monday.', c.Message_Body__c);
    }

    @IsTest
    static void unknownSenderGetsPoliteMessageAndIsLogged() {
        Test.startTest();
        Messaging.InboundEmailResult res = reply('nobody@example.com', 'Hello', 'Who is this?');
        Test.getEventBus().deliver();
        Test.stopTest();
        System.assertEquals(false, res.success);
        System.assertEquals(ConnectInboundEmailHandler.UNMATCHED_MESSAGE, res.message);
        System.assertEquals(1, [SELECT COUNT() FROM Error_Log__c WHERE Class_Name__c = 'ConnectInboundEmailHandler' AND Method_Name__c = 'unmatchedReply']);
    }

    @IsTest
    static void twoCandidatesWithSameEmailAreNotGuessed() {
        candidate('Twin One', 'shared@example.com');
        candidate('Twin Two', 'shared@example.com');
        Messaging.InboundEmailResult res = reply('shared@example.com', 'Hello', 'Hi');
        System.assertEquals(false, res.success);
        System.assertEquals(0, [SELECT COUNT() FROM Candidate_Communication__c]);
    }
}