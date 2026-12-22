@IsTest
private class CandidateBridgeReplyTest {

    static Account candidate(String email) {
        Account a = new Account(Name = 'Bridge Reply Candidate', Personal_Email__c = email,
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Candidates').getRecordTypeId());
        insert a;
        return a;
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
    static void candidateReplyToBridgeEmailBecomesAComment() {
        Account a = candidate('bridge.cand@example.com');
        FeedItem post = new FeedItem(ParentId = a.Id, Body = 'Please share your notice period.', Type = 'TextPost');
        insert post;
        Messaging.InboundEmailResult res = reply('bridge.cand@example.com', 'Re: Bridge Reply Candidate [Ref:' + post.Id + ']',
            'Two weeks.\n\nOn Mon, someone wrote:\n> Please share your notice period.');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        List<FeedComment> comments = [SELECT CommentBody FROM FeedComment WHERE FeedItemId = :post.Id];
        System.assertEquals(1, comments.size());
        System.assert(comments[0].CommentBody.contains('Two weeks.'), comments[0].CommentBody);
        System.assertEquals(0, [SELECT COUNT() FROM Candidate_Communication__c], 'bridge replies are not conversation replies');
    }

    @IsTest
    static void strangerCannotCommentWithAPostReference() {
        Account a = candidate('bridge.real@example.com');
        FeedItem post = new FeedItem(ParentId = a.Id, Body = 'Internal note', Type = 'TextPost');
        insert post;
        Messaging.InboundEmailResult res = reply('stranger@example.com', 'Re: x [Ref:' + post.Id + ']', 'Hello');
        System.assertEquals(false, res.success);
        System.assertEquals(0, [SELECT COUNT() FROM FeedComment WHERE FeedItemId = :post.Id]);
    }

    @IsTest
    static void conversationRepliesStillGoToTheConversation() {
        Account a = candidate('bridge.conv@example.com');
        insert new Candidate_Communication__c(Candidate_Account__c = a.Id, Channel__c = 'Email', Direction__c = 'Outbound',
            Source__c = 'Recruiter Console', Recipient__c = 'bridge.conv@example.com', Subject__c = 'Hi [QB-880001]',
            Message_Body__c = 'Hello', Sent_Date__c = Datetime.now(), Delivery_Status__c = 'Sent',
            Conversation_Ref__c = 'QB-880001', Conversation_Status__c = 'Waiting for Candidate');
        Messaging.InboundEmailResult res = reply('bridge.conv@example.com', 'Re: Hi [QB-880001]', 'Thanks');
        System.assertEquals(true, res.success, 'handler message: ' + res.message);
        System.assertEquals(1, [SELECT COUNT() FROM Candidate_Communication__c WHERE Direction__c = 'Inbound']);
    }
}